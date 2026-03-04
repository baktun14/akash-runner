package listener

import (
	"context"
	"fmt"
	"log/slog"
	"time"

	"github.com/akash-network/akash-runner/internal/config"
)

// JobEvent represents a job lifecycle event from GitHub.
type JobEvent struct {
	Type     string // "assigned", "started", "completed"
	JobID    int64
	RunnerID string
	Labels   []string
}

// PoolController is the interface the listener uses to communicate job demand.
type PoolController interface {
	// OnJobAssigned is called when GitHub assigns a job that needs a runner.
	OnJobAssigned(ctx context.Context, jobID int64, labels []string) error
	// OnJobCompleted is called when a job finishes.
	OnJobCompleted(ctx context.Context, jobID int64, runnerID string) error
}

// Listener connects to GitHub's Scale Set API and watches for job demand.
type Listener struct {
	config config.GitHubConfig
	pool   PoolController
}

// New creates a new GitHub Actions listener.
func New(cfg config.GitHubConfig, pool PoolController) (*Listener, error) {
	return &Listener{
		config: cfg,
		pool:   pool,
	}, nil
}

// Start begins listening for job demand from GitHub.
//
// Phase 2 implementation will use the Scale Set Client:
//
//	import "github.com/actions/scaleset"
//
//	// Create client with GitHub App auth
//	client, err := scaleset.NewClientWithGitHubApp(scaleset.ClientWithGitHubAppConfig{
//	    GitHubConfigURL: "https://github.com/my-org",
//	    GitHubAppAuth: scaleset.GitHubAppAuth{
//	        ClientID:       appClientID,
//	        InstallationID: installID,
//	        PrivateKey:     pemData,
//	    },
//	    SystemInfo: scaleset.SystemInfo{...},
//	})
//
//	// Create or get scale set
//	ss, _ := client.CreateRunnerScaleSet(ctx, &scaleset.RunnerScaleSet{
//	    Name:          "akash-runner",
//	    RunnerGroupId: 1,
//	})
//
//	// Start message session for long-polling
//	sessionClient, _ := client.MessageSessionClient(ctx, ss.Id, owner)
//
//	var lastMessageID int
//	for {
//	    msg, _ := sessionClient.GetMessage(ctx, lastMessageID, maxCapacity)
//	    if msg == nil { continue }
//	    lastMessageID = msg.MessageID
//
//	    // Handle job events
//	    for _, job := range msg.Statistics {
//	        pool.OnJobAssigned(ctx, job.JobID, job.RequestLabels)
//	    }
//
//	    _ = sessionClient.DeleteMessage(ctx, msg.MessageID)
//	}
//
// For Phase 1 (development/testing), we use a simple polling loop
// against the GitHub REST API.
func (l *Listener) Start(ctx context.Context) error {
	slog.Info("listener starting",
		"scale_set", l.config.ScaleSetName,
		"org", l.config.Org,
		"github_url", l.config.GitHubURL,
	)

	// TODO(phase2): Replace with Scale Set Client long-poll implementation.
	// The Scale Set Client provides near-instant job notifications via
	// long-polling (blocks ~50s per request), much better than REST API polling.

	ticker := time.NewTicker(10 * time.Second)
	defer ticker.Stop()

	for {
		select {
		case <-ctx.Done():
			slog.Info("listener shutting down")
			return nil
		case <-ticker.C:
			slog.Debug("polling for job demand...")
			if err := l.pollForJobs(ctx); err != nil {
				slog.Error("error polling for jobs", "error", err)
			}
		}
	}
}

// pollForJobs checks GitHub REST API for queued workflow runs.
// This is the Phase 1 implementation; Phase 2 replaces with Scale Set Client.
func (l *Listener) pollForJobs(ctx context.Context) error {
	// TODO(phase1): Implement REST API polling
	// GET /repos/{owner}/{repo}/actions/runs?status=queued
	// or GET /orgs/{org}/actions/runners (to check runner availability)
	//
	// For each queued job matching our labels:
	//   l.pool.OnJobAssigned(ctx, jobID, labels)
	//
	// For each completed job:
	//   l.pool.OnJobCompleted(ctx, jobID, runnerID)

	_ = fmt.Sprintf("polling %s for org %s", l.config.GitHubURL, l.config.Org)
	return nil
}
