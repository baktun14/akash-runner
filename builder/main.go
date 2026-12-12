// Command builder serves image builds over HTTP and runs them with kaniko in
// its own container.
//
// Akash containers can't create user namespaces or mount anything, so
// BuildKit, Docker and Buildah can't run there. kaniko can: it unpacks the
// base image over this container's own root filesystem and runs RUN steps
// directly as root. That is also why it gets a container to itself (the
// `builder` service of the build pool) instead of running inside a runner.
//
// POST /build
//
//	Authorization: Bearer $BUILDER_TOKEN
//	X-Build-Spec:  base64(JSON spec, see buildSpec)
//	body:          gzipped tar of the build context
//
// The response streams kaniko's output and ends with one line:
//
//	::builder-result:: {"exitCode":0,"digest":"sha256:..."}
//
// One build at a time; a busy builder answers 503 and the client retries.
// After a successful build kaniko's --cleanup empties the filesystem again.
// After a failed one the filesystem may be half-built, so the process exits
// and the container restarts from its image.
package main

import (
	"crypto/subtle"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"
)

const (
	executor     = "/kaniko/executor"
	jobsDir      = "/kaniko/jobs"
	dockerConfig = "/kaniko/.docker/config.json"
	maxContext   = 2 << 30 // 2 GiB
	buildTimeout = 45 * time.Minute
	resultPrefix = "::builder-result:: "
)

type buildSpec struct {
	Dockerfile   string            `json:"dockerfile"`
	Target       string            `json:"target,omitempty"`
	BuildArgs    map[string]string `json:"buildArgs,omitempty"`
	Labels       map[string]string `json:"labels,omitempty"`
	Destination  string            `json:"destination"`
	CacheRepo    string            `json:"cacheRepo,omitempty"`
	DockerConfig json.RawMessage   `json:"dockerConfig,omitempty"`
}

type result struct {
	ExitCode int    `json:"exitCode"`
	Digest   string `json:"digest,omitempty"`
	Error    string `json:"error,omitempty"`
}

type server struct {
	token    string
	insecure []string // registries kaniko may reach over plain HTTP (local tests)
	busy     sync.Mutex
}

func main() {
	token := os.Getenv("BUILDER_TOKEN")
	if token == "" {
		log.Fatal("BUILDER_TOKEN is required")
	}
	addr := os.Getenv("BUILDER_ADDR")
	if addr == "" {
		addr = ":9000"
	}
	s := &server{token: token, insecure: strings.Fields(os.Getenv("BUILDER_INSECURE_REGISTRIES"))}
	mux := http.NewServeMux()
	mux.HandleFunc("/healthz", s.health)
	mux.HandleFunc("/build", s.build)
	log.Printf("builder listening on %s", addr)
	srv := &http.Server{Addr: addr, Handler: mux, ReadHeaderTimeout: 30 * time.Second}
	log.Fatal(srv.ListenAndServe())
}

func (s *server) health(w http.ResponseWriter, _ *http.Request) {
	if !s.busy.TryLock() {
		fmt.Fprintln(w, "busy")
		return
	}
	s.busy.Unlock()
	fmt.Fprintln(w, "idle")
}

func (s *server) build(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "POST only", http.StatusMethodNotAllowed)
		return
	}
	got := strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")
	if subtle.ConstantTimeCompare([]byte(got), []byte(s.token)) != 1 {
		http.Error(w, "unauthorized", http.StatusUnauthorized)
		return
	}
	spec, err := parseSpec(r.Header.Get("X-Build-Spec"))
	if err != nil {
		http.Error(w, err.Error(), http.StatusBadRequest)
		return
	}
	if !s.busy.TryLock() {
		http.Error(w, "busy", http.StatusServiceUnavailable)
		return
	}
	defer s.busy.Unlock()

	res := s.run(w, r, spec)
	line, _ := json.Marshal(res)
	fmt.Fprintf(w, "\n%s%s\n", resultPrefix, line)
	flush(w)
	log.Printf("build of %s finished: %s", spec.Destination, line)

	if res.ExitCode != 0 {
		// kaniko may have left a half-built filesystem behind; start over
		// from the image rather than build on top of it.
		log.Print("failed build: exiting so the container restarts clean")
		time.Sleep(time.Second) // let the response reach the client
		os.Exit(1)
	}
}

func parseSpec(header string) (buildSpec, error) {
	var spec buildSpec
	raw, err := base64.StdEncoding.DecodeString(header)
	if err != nil {
		return spec, fmt.Errorf("X-Build-Spec: %w", err)
	}
	if err := json.Unmarshal(raw, &spec); err != nil {
		return spec, fmt.Errorf("X-Build-Spec: %w", err)
	}
	if spec.Destination == "" || spec.Dockerfile == "" {
		return spec, fmt.Errorf("dockerfile and destination are required")
	}
	clean := path.Clean(spec.Dockerfile)
	if path.IsAbs(clean) || strings.HasPrefix(clean, "..") {
		return spec, fmt.Errorf("dockerfile must be inside the context")
	}
	return spec, nil
}

// run saves the context, writes registry credentials, and runs kaniko with
// its output streamed to the client.
func (s *server) run(w http.ResponseWriter, r *http.Request, spec buildSpec) result {
	id := fmt.Sprintf("%d", time.Now().UnixNano())
	dir := filepath.Join(jobsDir, id)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return result{ExitCode: 1, Error: err.Error()}
	}
	defer os.RemoveAll(dir)

	ctxPath := filepath.Join(dir, "context.tar.gz")
	if err := saveBody(ctxPath, r.Body); err != nil {
		return result{ExitCode: 1, Error: "reading context: " + err.Error()}
	}
	if len(spec.DockerConfig) > 0 {
		if err := os.MkdirAll(filepath.Dir(dockerConfig), 0o700); err != nil {
			return result{ExitCode: 1, Error: err.Error()}
		}
		if err := os.WriteFile(dockerConfig, spec.DockerConfig, 0o600); err != nil {
			return result{ExitCode: 1, Error: err.Error()}
		}
		defer os.Remove(dockerConfig)
	}

	digestPath := filepath.Join(dir, "digest")
	w.Header().Set("Content-Type", "text/plain; charset=utf-8")
	w.WriteHeader(http.StatusOK)
	out := &streamWriter{w: w}
	fmt.Fprintf(out, "builder: kaniko → %s\n", spec.Destination)

	args := kanikoArgs(spec, ctxPath, digestPath)
	for _, reg := range s.insecure {
		args = append(args, "--insecure-registry="+reg)
	}
	cmd := exec.CommandContext(r.Context(), executor, args...)
	cmd.Stdout = io.MultiWriter(out, os.Stdout)
	cmd.Stderr = io.MultiWriter(out, os.Stderr)
	cmd.WaitDelay = 10 * time.Second
	timer := time.AfterFunc(buildTimeout, func() {
		if cmd.Process != nil {
			_ = cmd.Process.Kill()
		}
	})
	defer timer.Stop()

	if err := cmd.Run(); err != nil {
		code := 1
		if exitErr, ok := err.(*exec.ExitError); ok && exitErr.ExitCode() > 0 {
			code = exitErr.ExitCode()
		}
		return result{ExitCode: code, Error: err.Error()}
	}
	digest, err := os.ReadFile(digestPath)
	if err != nil {
		return result{ExitCode: 1, Error: "no digest: " + err.Error()}
	}
	return result{Digest: strings.TrimSpace(string(digest))}
}

func kanikoArgs(spec buildSpec, ctxPath, digestPath string) []string {
	args := []string{
		"--context=tar://" + ctxPath,
		"--dockerfile=" + spec.Dockerfile,
		"--destination=" + spec.Destination,
		"--digest-file=" + digestPath,
		"--cleanup",
		"--push-retry=3",
		"--snapshot-mode=redo",
		"--use-new-run",
	}
	if spec.Target != "" {
		args = append(args, "--target="+spec.Target)
	}
	for _, k := range sortedKeys(spec.BuildArgs) {
		args = append(args, "--build-arg="+k+"="+spec.BuildArgs[k])
	}
	for _, k := range sortedKeys(spec.Labels) {
		args = append(args, "--label="+k+"="+spec.Labels[k])
	}
	if spec.CacheRepo != "" {
		args = append(args, "--cache=true", "--cache-repo="+spec.CacheRepo)
	}
	return args
}

func saveBody(dst string, body io.Reader) error {
	f, err := os.OpenFile(dst, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o600)
	if err != nil {
		return err
	}
	n, err := io.Copy(f, io.LimitReader(body, maxContext+1))
	if cerr := f.Close(); err == nil {
		err = cerr
	}
	if err == nil && n > maxContext {
		err = fmt.Errorf("context larger than %d bytes", maxContext)
	}
	return err
}

func sortedKeys(m map[string]string) []string {
	keys := make([]string, 0, len(m))
	for k := range m {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	return keys
}

// streamWriter flushes every write so the client sees kaniko's output live.
type streamWriter struct {
	mu sync.Mutex
	w  http.ResponseWriter
}

func (s *streamWriter) Write(p []byte) (int, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	n, err := s.w.Write(p)
	flush(s.w)
	return n, err
}

func flush(w http.ResponseWriter) {
	if f, ok := w.(http.Flusher); ok {
		f.Flush()
	}
}
