package main

import (
	"encoding/base64"
	"reflect"
	"strings"
	"testing"
)

func encode(s string) string { return base64.StdEncoding.EncodeToString([]byte(s)) }

func TestParseSpec(t *testing.T) {
	cases := []struct {
		name, header, wantErr string
	}{
		{"valid", encode(`{"dockerfile":"docker/Dockerfile.bun","destination":"r/x:1"}`), ""},
		{"not base64", "%%%", "X-Build-Spec"},
		{"not json", encode("nope"), "X-Build-Spec"},
		{"no destination", encode(`{"dockerfile":"Dockerfile"}`), "required"},
		{"no dockerfile", encode(`{"destination":"r/x:1"}`), "required"},
		{"absolute dockerfile", encode(`{"dockerfile":"/etc/passwd","destination":"r/x:1"}`), "inside the context"},
		{"escaping dockerfile", encode(`{"dockerfile":"a/../../x","destination":"r/x:1"}`), "inside the context"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			_, err := parseSpec(c.header)
			if c.wantErr == "" && err != nil {
				t.Fatalf("unexpected error: %v", err)
			}
			if c.wantErr != "" && (err == nil || !strings.Contains(err.Error(), c.wantErr)) {
				t.Fatalf("want error containing %q, got %v", c.wantErr, err)
			}
		})
	}
}

func TestKanikoArgs(t *testing.T) {
	spec := buildSpec{
		Dockerfile:  "docker/Dockerfile.bun",
		Target:      "api",
		BuildArgs:   map[string]string{"WORKSPACE": "api", "GIT_SHA": "abc"},
		Labels:      map[string]string{"b": "2", "a": "1"},
		Destination: "r/onecay-api:build-1",
		CacheRepo:   "r/kaniko-cache/onecay-api",
	}
	got := kanikoArgs(spec, "/ctx.tgz", "/digest")
	want := []string{
		"--context=tar:///ctx.tgz",
		"--dockerfile=docker/Dockerfile.bun",
		"--destination=r/onecay-api:build-1",
		"--digest-file=/digest",
		"--cleanup",
		"--push-retry=3",
		"--snapshot-mode=redo",
		"--use-new-run",
		"--target=api",
		"--build-arg=GIT_SHA=abc",
		"--build-arg=WORKSPACE=api",
		"--label=a=1",
		"--label=b=2",
		"--cache=true",
		"--cache-repo=r/kaniko-cache/onecay-api",
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("args\n got %q\nwant %q", got, want)
	}

	bare := kanikoArgs(buildSpec{Dockerfile: "Dockerfile", Destination: "r/x:1"}, "/c", "/d")
	for _, a := range bare {
		if strings.HasPrefix(a, "--target") || strings.HasPrefix(a, "--cache") {
			t.Fatalf("unexpected %q without target/cache", a)
		}
	}
}
