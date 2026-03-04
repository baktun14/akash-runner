package main

import (
	"context"
	"fmt"
	"log/slog"
	"os"
	"os/signal"
	"syscall"

	"github.com/akash-network/akash-runner/internal/config"
	"github.com/akash-network/akash-runner/internal/listener"
	"github.com/akash-network/akash-runner/internal/pool"
	"github.com/akash-network/akash-runner/internal/provisioner"
)

func main() {
	cfg, err := config.Load()
	if err != nil {
		slog.Error("failed to load config", "error", err)
		os.Exit(1)
	}

	logLevel := slog.LevelInfo
	if cfg.Debug {
		logLevel = slog.LevelDebug
	}
	logger := slog.New(slog.NewJSONHandler(os.Stdout, &slog.HandlerOptions{Level: logLevel}))
	slog.SetDefault(logger)

	slog.Info("starting akash-actions-controller",
		"github_org", cfg.GitHub.Org,
		"runner_image", cfg.Akash.RunnerImage,
		"scale_set_name", cfg.GitHub.ScaleSetName,
		"min_runners", cfg.Pool.MinRunners,
		"max_runners", cfg.Pool.MaxRunners,
	)

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	sigCh := make(chan os.Signal, 1)
	signal.Notify(sigCh, syscall.SIGINT, syscall.SIGTERM)
	go func() {
		sig := <-sigCh
		slog.Info("received shutdown signal", "signal", sig)
		cancel()
	}()

	// Initialize Akash provisioner
	akashProvisioner, err := provisioner.New(cfg.Akash)
	if err != nil {
		slog.Error("failed to create akash provisioner", "error", err)
		os.Exit(1)
	}

	// Initialize pool manager
	poolManager := pool.NewManager(akashProvisioner, cfg.Pool)

	// Initialize GitHub Scale Set listener
	ghListener, err := listener.New(cfg.GitHub, poolManager)
	if err != nil {
		slog.Error("failed to create github listener", "error", err)
		os.Exit(1)
	}

	// Start pool manager (background goroutine for health checks, scaling)
	go poolManager.Run(ctx)

	// Start listening for GitHub Actions jobs (blocking)
	slog.Info("controller started, listening for GitHub Actions jobs...")
	if err := ghListener.Start(ctx); err != nil {
		slog.Error("controller exited with error", "error", err)
	}

	// Graceful shutdown: drain pool and close all leases
	slog.Info("shutting down, draining pool...")
	if err := poolManager.DrainAll(ctx); err != nil {
		slog.Error("pool drain error", "error", err)
	}

	fmt.Println("akash-actions-controller stopped")
}
