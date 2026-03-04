package provisioner

import (
	"fmt"
	"strings"
)

// SDLParams holds parameters for generating an Akash SDL manifest.
type SDLParams struct {
	RunnerID         string
	Image            string
	CPUUnits         int
	MemorySize       string
	StorageSize      string
	MaxPricePerBlock int64

	// Optional overrides
	RunnerToken string   // registration token (Phase 1 manual mode)
	JITConfig   string   // base64 JIT config (Phase 2 pool mode)
	Labels      []string // runner labels
	GitHubOrg   string
	GitHubRepo  string
	GitHubURL   string
}

// GenerateSDL produces an Akash SDL v2.0 manifest for a runner deployment.
func GenerateSDL(params SDLParams) string {
	labels := "akash-runner"
	if len(params.Labels) > 0 {
		labels = strings.Join(params.Labels, ",")
	}

	githubURL := params.GitHubURL
	if githubURL == "" {
		githubURL = "https://github.com"
	}

	// Build environment variables
	envVars := []string{
		fmt.Sprintf("RUNNER_NAME=%s", params.RunnerID),
		fmt.Sprintf("RUNNER_LABELS=%s", labels),
		"RUNNER_WORKDIR=/home/runner/_work",
		fmt.Sprintf("GITHUB_URL=%s", githubURL),
	}

	if params.GitHubOrg != "" {
		envVars = append(envVars, fmt.Sprintf("GITHUB_ORG=%s", params.GitHubOrg))
	}
	if params.GitHubRepo != "" {
		envVars = append(envVars, fmt.Sprintf("GITHUB_REPOSITORY=%s", params.GitHubRepo))
	}

	// Auth mode
	if params.JITConfig != "" {
		envVars = append(envVars, fmt.Sprintf("RUNNER_JIT_CONFIG=%s", params.JITConfig))
	} else if params.RunnerToken != "" {
		envVars = append(envVars, fmt.Sprintf("RUNNER_TOKEN=%s", params.RunnerToken))
	}

	// Format env block
	var envBlock strings.Builder
	for _, env := range envVars {
		envBlock.WriteString(fmt.Sprintf("      - %s\n", env))
	}

	return fmt.Sprintf(`---
version: "2.0"

services:
  runner:
    image: %s
    env:
%s    expose:
      - port: 443
        proto: tcp
        to:
          - global: true
      - port: 8080
        proto: tcp
        to:
          - global: true

profiles:
  compute:
    runner:
      resources:
        cpu:
          units: %d
        memory:
          size: %s
        storage:
          - size: %s

  placement:
    akash:
      pricing:
        runner:
          denom: uakt
          amount: %d

deployment:
  runner:
    akash:
      profile: runner
      count: 1
`, params.Image, envBlock.String(), params.CPUUnits, params.MemorySize, params.StorageSize, params.MaxPricePerBlock)
}
