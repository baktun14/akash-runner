package config

import (
	"fmt"
	"os"
	"strconv"
	"time"
)

// Config holds all configuration for the controller.
type Config struct {
	GitHub GitHubConfig
	Akash  AkashConfig
	Pool   PoolConfig
	Debug  bool
}

// GitHubConfig holds GitHub-related configuration.
type GitHubConfig struct {
	// Authentication: either PAT or GitHub App
	AccessToken   string // PAT-based auth
	AppClientID   string // GitHub App auth (client ID)
	AppInstallID  int64
	AppPrivateKey string // PEM-encoded private key or path to PEM file

	// Target
	Org        string // GitHub organization
	Repository string // optional: scope to single repo

	// Scale Set
	ScaleSetName string // label for the scale set (default: "akash-runner")
	GitHubURL    string // default: "https://github.com"
}

// AkashConfig holds Akash-related configuration.
type AkashConfig struct {
	// Wallet / Auth
	KeyName string // akash wallet key name
	ChainID string // default: "akashnet-2"
	Node    string // akash RPC node URL

	// Runner
	RunnerImage string // docker image for the runner

	// Resources (defaults for runner containers)
	CPUUnits    int    // default: 4
	MemorySize  string // default: "8Gi"
	StorageSize string // default: "20Gi"

	// Pricing
	MaxPricePerBlock int64 // max uakt per block willing to pay

	// Timeouts
	DeployTimeout time.Duration // how long to wait for deployment to be ready
	BidTimeout    time.Duration // how long to wait for bids
}

// PoolConfig holds runner pool configuration.
type PoolConfig struct {
	MinRunners       int           // minimum warm runners (default: 0)
	MaxRunners       int           // maximum concurrent runners (default: 10)
	IdleTimeout      time.Duration // close idle runners after this duration (default: 15m)
	HealthInterval   time.Duration // health check interval (default: 30s)
	ScaleUpCooldown  time.Duration // min time between scale-up events (default: 30s)
}

// Load reads configuration from environment variables.
func Load() (*Config, error) {
	cfg := &Config{
		GitHub: GitHubConfig{
			AccessToken:  os.Getenv("GITHUB_TOKEN"),
			AppClientID:  os.Getenv("GITHUB_APP_CLIENT_ID"),
			AppPrivateKey: os.Getenv("GITHUB_APP_PRIVATE_KEY"),
			Org:          os.Getenv("GITHUB_ORG"),
			Repository:   os.Getenv("GITHUB_REPOSITORY"),
			ScaleSetName: envOrDefault("SCALE_SET_NAME", "akash-runner"),
			GitHubURL:    envOrDefault("GITHUB_URL", "https://github.com"),
		},
		Akash: AkashConfig{
			KeyName:          envOrDefault("AKASH_KEY_NAME", "default"),
			ChainID:          envOrDefault("AKASH_CHAIN_ID", "akashnet-2"),
			Node:             envOrDefault("AKASH_NODE", "https://rpc.akashnet.net:443"),
			RunnerImage:      os.Getenv("RUNNER_IMAGE"),
			CPUUnits:         envOrDefaultInt("RUNNER_CPU", 4),
			MemorySize:       envOrDefault("RUNNER_MEMORY", "8Gi"),
			StorageSize:      envOrDefault("RUNNER_STORAGE", "20Gi"),
			MaxPricePerBlock: int64(envOrDefaultInt("AKASH_MAX_PRICE", 1000)),
			DeployTimeout:    envOrDefaultDuration("DEPLOY_TIMEOUT", 5*time.Minute),
			BidTimeout:       envOrDefaultDuration("BID_TIMEOUT", 60*time.Second),
		},
		Pool: PoolConfig{
			MinRunners:      envOrDefaultInt("MIN_RUNNERS", 0),
			MaxRunners:      envOrDefaultInt("MAX_RUNNERS", 10),
			IdleTimeout:     envOrDefaultDuration("IDLE_TIMEOUT", 15*time.Minute),
			HealthInterval:  envOrDefaultDuration("HEALTH_INTERVAL", 30*time.Second),
			ScaleUpCooldown: envOrDefaultDuration("SCALE_UP_COOLDOWN", 30*time.Second),
		},
		Debug: os.Getenv("DEBUG") == "true",
	}

	// GitHub App auth
	if installID := os.Getenv("GITHUB_APP_INSTALL_ID"); installID != "" {
		id, err := strconv.ParseInt(installID, 10, 64)
		if err != nil {
			return nil, fmt.Errorf("invalid GITHUB_APP_INSTALL_ID: %w", err)
		}
		cfg.GitHub.AppInstallID = id
	}

	if err := validate(cfg); err != nil {
		return nil, err
	}

	return cfg, nil
}

func validate(cfg *Config) error {
	if cfg.GitHub.AccessToken == "" && cfg.GitHub.AppClientID == "" {
		return fmt.Errorf("either GITHUB_TOKEN or GITHUB_APP_CLIENT_ID must be set")
	}
	if cfg.GitHub.Org == "" && cfg.GitHub.Repository == "" {
		return fmt.Errorf("either GITHUB_ORG or GITHUB_REPOSITORY must be set")
	}
	if cfg.Akash.RunnerImage == "" {
		return fmt.Errorf("RUNNER_IMAGE must be set")
	}
	if cfg.Pool.MaxRunners < 1 {
		return fmt.Errorf("MAX_RUNNERS must be at least 1")
	}
	if cfg.Pool.MinRunners > cfg.Pool.MaxRunners {
		return fmt.Errorf("MIN_RUNNERS (%d) cannot exceed MAX_RUNNERS (%d)", cfg.Pool.MinRunners, cfg.Pool.MaxRunners)
	}
	return nil
}

func envOrDefault(key, defaultVal string) string {
	if val := os.Getenv(key); val != "" {
		return val
	}
	return defaultVal
}

func envOrDefaultInt(key string, defaultVal int) int {
	if val := os.Getenv(key); val != "" {
		if i, err := strconv.Atoi(val); err == nil {
			return i
		}
	}
	return defaultVal
}

func envOrDefaultDuration(key string, defaultVal time.Duration) time.Duration {
	if val := os.Getenv(key); val != "" {
		if d, err := time.ParseDuration(val); err == nil {
			return d
		}
	}
	return defaultVal
}
