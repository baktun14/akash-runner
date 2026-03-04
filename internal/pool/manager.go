package pool

import (
	"context"
	"fmt"
	"log/slog"
	"sync"
	"time"

	"github.com/akash-network/akash-runner/internal/config"
)

// RunnerState represents the current state of a pooled runner.
type RunnerState string

const (
	RunnerIdle         RunnerState = "idle"
	RunnerBusy         RunnerState = "busy"
	RunnerProvisioning RunnerState = "provisioning"
	RunnerUnhealthy    RunnerState = "unhealthy"
	RunnerDraining     RunnerState = "draining"
)

// Runner tracks a single runner in the pool backed by an Akash lease.
type Runner struct {
	ID           string      // unique runner identifier
	LeaseID      string      // akash lease backing this runner
	DeploySeq    string      // akash deployment sequence
	Provider     string      // akash provider address
	State        RunnerState
	CurrentJobID int64       // job currently running (0 if idle)
	CreatedAt    time.Time
	LastJobAt    time.Time   // when the last job started
	IdleSince    time.Time   // when the runner became idle
	JobsRun      int         // total jobs run on this runner
}

// Provisioner is the interface for creating/destroying Akash leases.
type Provisioner interface {
	CreateLease(ctx context.Context, runnerID string) (*LeaseInfo, error)
	CloseLease(ctx context.Context, leaseID string) error
	HealthCheck(ctx context.Context, leaseID string) error
	SendJITConfig(ctx context.Context, leaseID string, jitConfig string) error
}

// LeaseInfo contains information about a newly created Akash lease.
type LeaseInfo struct {
	LeaseID   string
	DeploySeq string
	Provider  string
}

// Manager manages a pool of warm runners on Akash.
type Manager struct {
	provisioner Provisioner
	config      config.PoolConfig
	runners     map[string]*Runner // runnerID -> Runner
	jobMap      map[int64]string   // jobID -> runnerID
	mu          sync.RWMutex

	lastScaleUp time.Time
}

// NewManager creates a new pool manager.
func NewManager(p Provisioner, cfg config.PoolConfig) *Manager {
	return &Manager{
		provisioner: p,
		config:      cfg,
		runners:     make(map[string]*Runner),
		jobMap:      make(map[int64]string),
	}
}

// Run starts the pool manager background loop for health checks and scaling.
func (m *Manager) Run(ctx context.Context) {
	slog.Info("pool manager started",
		"min_runners", m.config.MinRunners,
		"max_runners", m.config.MaxRunners,
		"idle_timeout", m.config.IdleTimeout,
	)

	// Ensure minimum pool size
	m.ensureMinPool(ctx)

	healthTicker := time.NewTicker(m.config.HealthInterval)
	idleTicker := time.NewTicker(30 * time.Second)
	defer healthTicker.Stop()
	defer idleTicker.Stop()

	for {
		select {
		case <-ctx.Done():
			slog.Info("pool manager shutting down")
			return
		case <-healthTicker.C:
			m.healthCheckAll(ctx)
		case <-idleTicker.C:
			m.scaleDownIdle(ctx)
			m.ensureMinPool(ctx)
		}
	}
}

// OnJobAssigned handles a new job that needs a runner.
// Called by the listener when GitHub assigns a job.
func (m *Manager) OnJobAssigned(ctx context.Context, jobID int64, labels []string) error {
	m.mu.Lock()

	// Check if we already have a runner for this job
	if _, exists := m.jobMap[jobID]; exists {
		m.mu.Unlock()
		slog.Debug("job already assigned to runner", "job_id", jobID)
		return nil
	}

	// Find an idle runner
	var idleRunner *Runner
	for _, r := range m.runners {
		if r.State == RunnerIdle {
			idleRunner = r
			break
		}
	}

	if idleRunner != nil {
		// Dispatch to idle runner
		idleRunner.State = RunnerBusy
		idleRunner.CurrentJobID = jobID
		idleRunner.LastJobAt = time.Now()
		idleRunner.JobsRun++
		m.jobMap[jobID] = idleRunner.ID
		m.mu.Unlock()

		slog.Info("dispatching job to idle runner",
			"job_id", jobID,
			"runner_id", idleRunner.ID,
			"provider", idleRunner.Provider,
			"jobs_run", idleRunner.JobsRun,
		)

		// TODO(phase2): Send JIT config to the runner
		// jitConfig, err := scaleSetClient.GenerateJitRunnerConfig(ctx, ...)
		// m.provisioner.SendJITConfig(ctx, idleRunner.LeaseID, jitConfig)
		return nil
	}

	// No idle runner available — check if we can scale up
	total := len(m.runners)
	m.mu.Unlock()

	if total >= m.config.MaxRunners {
		slog.Warn("max runners reached, job must wait",
			"job_id", jobID,
			"max_runners", m.config.MaxRunners,
			"current", total,
		)
		return fmt.Errorf("max runners (%d) reached, cannot scale up", m.config.MaxRunners)
	}

	// Scale up
	slog.Info("no idle runners, scaling up", "job_id", jobID, "current_pool", total)
	return m.scaleUp(ctx, jobID)
}

// OnJobCompleted handles a job finishing.
// Called by the listener when GitHub reports job completion.
func (m *Manager) OnJobCompleted(ctx context.Context, jobID int64, runnerID string) error {
	m.mu.Lock()
	defer m.mu.Unlock()

	rid, exists := m.jobMap[jobID]
	if !exists {
		slog.Debug("job not tracked", "job_id", jobID)
		return nil
	}

	runner, ok := m.runners[rid]
	if !ok {
		delete(m.jobMap, jobID)
		return nil
	}

	runner.State = RunnerIdle
	runner.CurrentJobID = 0
	runner.IdleSince = time.Now()
	delete(m.jobMap, jobID)

	slog.Info("job completed, runner returned to pool",
		"job_id", jobID,
		"runner_id", runner.ID,
		"total_jobs", runner.JobsRun,
	)

	return nil
}

// DrainAll gracefully shuts down all runners in the pool.
func (m *Manager) DrainAll(ctx context.Context) error {
	m.mu.Lock()
	runners := make([]*Runner, 0, len(m.runners))
	for _, r := range m.runners {
		r.State = RunnerDraining
		runners = append(runners, r)
	}
	m.mu.Unlock()

	var lastErr error
	for _, r := range runners {
		slog.Info("draining runner", "runner_id", r.ID, "lease", r.LeaseID)
		if err := m.provisioner.CloseLease(ctx, r.LeaseID); err != nil {
			slog.Error("failed to close lease during drain", "runner_id", r.ID, "error", err)
			lastErr = err
		}
	}

	m.mu.Lock()
	m.runners = make(map[string]*Runner)
	m.jobMap = make(map[int64]string)
	m.mu.Unlock()

	return lastErr
}

// Stats returns current pool statistics.
func (m *Manager) Stats() PoolStats {
	m.mu.RLock()
	defer m.mu.RUnlock()

	stats := PoolStats{Total: len(m.runners)}
	for _, r := range m.runners {
		switch r.State {
		case RunnerIdle:
			stats.Idle++
		case RunnerBusy:
			stats.Busy++
		case RunnerProvisioning:
			stats.Provisioning++
		case RunnerUnhealthy:
			stats.Unhealthy++
		case RunnerDraining:
			stats.Draining++
		}
	}
	return stats
}

// PoolStats holds pool statistics.
type PoolStats struct {
	Total        int
	Idle         int
	Busy         int
	Provisioning int
	Unhealthy    int
	Draining     int
}

// scaleUp creates a new Akash lease and adds a runner to the pool.
func (m *Manager) scaleUp(ctx context.Context, jobID int64) error {
	// Enforce cooldown
	m.mu.RLock()
	if time.Since(m.lastScaleUp) < m.config.ScaleUpCooldown {
		m.mu.RUnlock()
		slog.Debug("scale-up cooldown active, skipping")
		return nil
	}
	m.mu.RUnlock()

	runnerID := fmt.Sprintf("akash-runner-%d", time.Now().UnixNano())

	// Add runner in provisioning state
	runner := &Runner{
		ID:        runnerID,
		State:     RunnerProvisioning,
		CreatedAt: time.Now(),
	}

	m.mu.Lock()
	m.runners[runnerID] = runner
	m.lastScaleUp = time.Now()
	m.mu.Unlock()

	slog.Info("creating new akash lease for runner", "runner_id", runnerID)

	lease, err := m.provisioner.CreateLease(ctx, runnerID)
	if err != nil {
		// Remove failed runner from pool
		m.mu.Lock()
		delete(m.runners, runnerID)
		m.mu.Unlock()
		return fmt.Errorf("failed to create lease for runner %s: %w", runnerID, err)
	}

	m.mu.Lock()
	runner.LeaseID = lease.LeaseID
	runner.DeploySeq = lease.DeploySeq
	runner.Provider = lease.Provider
	runner.State = RunnerIdle
	runner.IdleSince = time.Now()

	// If this scale-up was triggered by a job, assign it
	if jobID > 0 {
		runner.State = RunnerBusy
		runner.CurrentJobID = jobID
		runner.LastJobAt = time.Now()
		runner.JobsRun = 1
		m.jobMap[jobID] = runnerID
	}
	m.mu.Unlock()

	slog.Info("runner ready",
		"runner_id", runnerID,
		"lease", lease.LeaseID,
		"provider", lease.Provider,
	)

	return nil
}

// ensureMinPool creates runners to meet the minimum pool size.
func (m *Manager) ensureMinPool(ctx context.Context) {
	m.mu.RLock()
	total := len(m.runners)
	needed := m.config.MinRunners - total
	m.mu.RUnlock()

	for i := 0; i < needed; i++ {
		if err := m.scaleUp(ctx, 0); err != nil {
			slog.Error("failed to scale up to minimum", "error", err)
			return
		}
	}
}

// scaleDownIdle closes runners that have been idle longer than the timeout.
func (m *Manager) scaleDownIdle(ctx context.Context) {
	m.mu.RLock()
	var toClose []*Runner
	activeCount := 0
	for _, r := range m.runners {
		if r.State != RunnerDraining && r.State != RunnerUnhealthy {
			activeCount++
		}
		if r.State == RunnerIdle && time.Since(r.IdleSince) > m.config.IdleTimeout {
			// Don't scale below minimum
			if activeCount > m.config.MinRunners {
				toClose = append(toClose, r)
				activeCount--
			}
		}
	}
	m.mu.RUnlock()

	for _, r := range toClose {
		slog.Info("closing idle runner",
			"runner_id", r.ID,
			"idle_for", time.Since(r.IdleSince),
		)

		m.mu.Lock()
		r.State = RunnerDraining
		m.mu.Unlock()

		if err := m.provisioner.CloseLease(ctx, r.LeaseID); err != nil {
			slog.Error("failed to close idle runner", "runner_id", r.ID, "error", err)
			continue
		}

		m.mu.Lock()
		delete(m.runners, r.ID)
		m.mu.Unlock()
	}
}

// healthCheckAll checks the health of all active runners.
func (m *Manager) healthCheckAll(ctx context.Context) {
	m.mu.RLock()
	var toCheck []*Runner
	for _, r := range m.runners {
		if r.State == RunnerIdle || r.State == RunnerBusy {
			toCheck = append(toCheck, r)
		}
	}
	m.mu.RUnlock()

	for _, r := range toCheck {
		if err := m.provisioner.HealthCheck(ctx, r.LeaseID); err != nil {
			slog.Warn("runner health check failed",
				"runner_id", r.ID,
				"lease", r.LeaseID,
				"error", err,
			)

			m.mu.Lock()
			r.State = RunnerUnhealthy
			// If the runner was busy, unmap the job so it can be re-queued
			if r.CurrentJobID > 0 {
				delete(m.jobMap, r.CurrentJobID)
				r.CurrentJobID = 0
			}
			m.mu.Unlock()

			// Attempt to close and replace
			go m.replaceUnhealthy(ctx, r)
		}
	}
}

// replaceUnhealthy closes an unhealthy runner and creates a replacement.
func (m *Manager) replaceUnhealthy(ctx context.Context, r *Runner) {
	slog.Info("replacing unhealthy runner", "runner_id", r.ID)

	_ = m.provisioner.CloseLease(ctx, r.LeaseID)

	m.mu.Lock()
	delete(m.runners, r.ID)
	m.mu.Unlock()

	// Scale up a replacement if needed
	m.ensureMinPool(ctx)
}
