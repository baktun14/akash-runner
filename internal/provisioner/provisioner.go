package provisioner

import (
	"context"
	"fmt"
	"log/slog"
	"sync"
	"time"

	"github.com/akash-network/akash-runner/internal/config"
	"github.com/akash-network/akash-runner/internal/pool"
)

// Provisioner manages Akash deployments for GitHub Actions runners.
type Provisioner struct {
	config config.AkashConfig
	leases map[string]*LeaseRecord // leaseID -> record
	mu     sync.RWMutex
}

// LeaseRecord tracks an active Akash lease.
type LeaseRecord struct {
	LeaseID   string
	DeploySeq string
	Provider  string
	RunnerID  string
	CreatedAt time.Time
	Cost      int64 // accumulated uakt
}

// New creates a new Akash provisioner.
func New(cfg config.AkashConfig) (*Provisioner, error) {
	// TODO(phase2): Initialize Akash client using chain-sdk:
	//
	//   import "pkg.akt.dev/go"
	//
	//   The chain-sdk provides:
	//   - pkg.akt.dev/go/node/deployment/v1beta4 (MsgCreateDeployment, MsgCloseDeployment)
	//   - pkg.akt.dev/go/node/market/v1beta5 (MsgCreateLease, bid queries)
	//   - pkg.akt.dev/go/sdl (SDL parsing)

	return &Provisioner{
		config: cfg,
		leases: make(map[string]*LeaseRecord),
	}, nil
}

// CreateLease creates a new Akash deployment and returns lease info.
// This is called by the pool manager when scaling up.
//
// The full flow:
//  1. Generate SDL manifest with runner config
//  2. Submit MsgCreateDeployment to Akash blockchain (+ escrow deposit)
//  3. Wait for provider bids (up to BidTimeout)
//  4. Select best bid (lowest price for now)
//  5. Submit MsgCreateLease to accept bid
//  6. Upload manifest to provider via HTTP
//  7. Wait for container to be running
func (p *Provisioner) CreateLease(ctx context.Context, runnerID string) (*pool.LeaseInfo, error) {
	slog.Info("creating akash lease",
		"runner_id", runnerID,
		"image", p.config.RunnerImage,
		"cpu", p.config.CPUUnits,
		"memory", p.config.MemorySize,
		"storage", p.config.StorageSize,
	)

	// Step 1: Generate SDL
	sdl := GenerateSDL(SDLParams{
		RunnerID:         runnerID,
		Image:            p.config.RunnerImage,
		CPUUnits:         p.config.CPUUnits,
		MemorySize:       p.config.MemorySize,
		StorageSize:      p.config.StorageSize,
		MaxPricePerBlock: p.config.MaxPricePerBlock,
	})
	slog.Debug("generated SDL", "runner_id", runnerID)

	// Step 2: Submit deployment
	dseq, err := p.submitDeployment(ctx, sdl)
	if err != nil {
		return nil, fmt.Errorf("submit deployment: %w", err)
	}
	slog.Info("deployment submitted", "runner_id", runnerID, "dseq", dseq)

	// Step 3-4: Wait for bids and select
	provider, err := p.waitForBid(ctx, dseq)
	if err != nil {
		_ = p.closeDeployment(ctx, dseq)
		return nil, fmt.Errorf("wait for bid: %w", err)
	}
	slog.Info("bid selected", "runner_id", runnerID, "provider", provider)

	// Step 5: Create lease
	leaseID, err := p.createLease(ctx, dseq, provider)
	if err != nil {
		_ = p.closeDeployment(ctx, dseq)
		return nil, fmt.Errorf("create lease: %w", err)
	}

	// Step 6: Upload manifest
	if err := p.uploadManifest(ctx, dseq, provider, sdl); err != nil {
		_ = p.closeLease(ctx, leaseID)
		return nil, fmt.Errorf("upload manifest: %w", err)
	}

	// Step 7: Wait for container ready
	if err := p.waitForReady(ctx, leaseID, provider); err != nil {
		_ = p.closeLease(ctx, leaseID)
		return nil, fmt.Errorf("wait for ready: %w", err)
	}

	// Track the lease
	record := &LeaseRecord{
		LeaseID:   leaseID,
		DeploySeq: dseq,
		Provider:  provider,
		RunnerID:  runnerID,
		CreatedAt: time.Now(),
	}

	p.mu.Lock()
	p.leases[leaseID] = record
	p.mu.Unlock()

	slog.Info("lease active",
		"runner_id", runnerID,
		"lease", leaseID,
		"provider", provider,
	)

	return &pool.LeaseInfo{
		LeaseID:   leaseID,
		DeploySeq: dseq,
		Provider:  provider,
	}, nil
}

// CloseLease tears down an Akash lease.
func (p *Provisioner) CloseLease(ctx context.Context, leaseID string) error {
	p.mu.RLock()
	record, exists := p.leases[leaseID]
	p.mu.RUnlock()

	if !exists {
		return fmt.Errorf("lease %s not found", leaseID)
	}

	slog.Info("closing lease",
		"lease", leaseID,
		"runner_id", record.RunnerID,
		"duration", time.Since(record.CreatedAt),
	)

	if err := p.closeLease(ctx, leaseID); err != nil {
		return fmt.Errorf("close lease: %w", err)
	}

	if err := p.closeDeployment(ctx, record.DeploySeq); err != nil {
		slog.Error("failed to close deployment", "dseq", record.DeploySeq, "error", err)
	}

	p.mu.Lock()
	delete(p.leases, leaseID)
	p.mu.Unlock()

	return nil
}

// HealthCheck checks if a lease's container is still running.
func (p *Provisioner) HealthCheck(ctx context.Context, leaseID string) error {
	p.mu.RLock()
	record, exists := p.leases[leaseID]
	p.mu.RUnlock()

	if !exists {
		return fmt.Errorf("lease %s not found", leaseID)
	}

	return p.checkLeaseStatus(ctx, record.LeaseID, record.Provider)
}

// SendJITConfig sends a JIT runner configuration to a running container.
func (p *Provisioner) SendJITConfig(ctx context.Context, leaseID string, jitConfig string) error {
	p.mu.RLock()
	record, exists := p.leases[leaseID]
	p.mu.RUnlock()

	if !exists {
		return fmt.Errorf("lease %s not found", leaseID)
	}

	return p.execInContainer(ctx, record.LeaseID, record.Provider, jitConfig)
}

// ActiveLeases returns the count of tracked leases.
func (p *Provisioner) ActiveLeases() int {
	p.mu.RLock()
	defer p.mu.RUnlock()
	return len(p.leases)
}

// --- Akash blockchain operations (stubs for Phase 1, implement in Phase 2) ---
// These will use pkg.akt.dev/go (chain-sdk) for blockchain interactions
// and direct HTTP to providers for manifest upload and container management.

func (p *Provisioner) submitDeployment(ctx context.Context, sdl string) (string, error) {
	// TODO(phase2): Parse SDL, construct MsgCreateDeployment, broadcast tx
	//
	// Using chain-sdk:
	//   import "pkg.akt.dev/go/node/deployment/v1beta4"
	//
	//   msg := &v1beta4.MsgCreateDeployment{
	//       ID:      deploymentID,
	//       Groups:  groups,  // parsed from SDL
	//       Deposit: sdk.NewCoin("uakt", deposit),
	//   }
	//   txResp, err := txClient.BroadcastTx(ctx, msg)
	//   return txResp.TxResponse.Txhash (dseq from deployment ID)

	return "", fmt.Errorf("not implemented: submit deployment to akash blockchain")
}

func (p *Provisioner) waitForBid(ctx context.Context, dseq string) (string, error) {
	// TODO(phase2): Poll for bids, select lowest price
	//
	//   import "pkg.akt.dev/go/node/market/v1beta5"
	//
	//   queryClient := v1beta5.NewQueryClient(conn)
	//   bids, err := queryClient.Bids(ctx, &v1beta5.QueryBidsRequest{
	//       Filters: v1beta5.BidFilters{Owner: owner, DSeq: dseq, State: "open"},
	//   })
	//   // Select bid with lowest price
	//   // Return provider address

	return "", fmt.Errorf("not implemented: wait for and select bid")
}

func (p *Provisioner) createLease(ctx context.Context, dseq, provider string) (string, error) {
	// TODO(phase2): Accept bid, create lease
	//
	//   msg := &v1beta5.MsgCreateLease{BidID: bidID}
	//   txResp, err := txClient.BroadcastTx(ctx, msg)

	return "", fmt.Errorf("not implemented: create lease")
}

func (p *Provisioner) uploadManifest(ctx context.Context, dseq, provider, sdl string) error {
	// TODO(phase2): HTTP POST manifest to provider
	//
	//   Provider endpoint: https://<provider>/deployment/<dseq>/manifest
	//   With JWT auth (Mainnet 14+) or mTLS cert

	return fmt.Errorf("not implemented: upload manifest")
}

func (p *Provisioner) waitForReady(ctx context.Context, leaseID, provider string) error {
	// TODO(phase2): Poll provider status endpoint until container is running
	//
	//   GET https://<provider>/lease/<leaseID>/status
	//   Wait for services[0].status == "running"

	return fmt.Errorf("not implemented: wait for container ready")
}

func (p *Provisioner) closeLease(ctx context.Context, leaseID string) error {
	// TODO(phase2): Close lease to stop billing
	return fmt.Errorf("not implemented: close lease")
}

func (p *Provisioner) closeDeployment(ctx context.Context, dseq string) error {
	// TODO(phase2): Close deployment, recover escrow deposit
	//
	//   msg := &v1beta4.MsgCloseDeployment{ID: deploymentID}
	//   txResp, err := txClient.BroadcastTx(ctx, msg)

	return fmt.Errorf("not implemented: close deployment")
}

func (p *Provisioner) checkLeaseStatus(ctx context.Context, leaseID, provider string) error {
	// TODO(phase2): Query provider for container status
	return fmt.Errorf("not implemented: check lease status")
}

func (p *Provisioner) execInContainer(ctx context.Context, leaseID, provider, command string) error {
	// TODO(phase2): Execute command in running container via provider API
	// This is how we'll send JIT configs to warm runners
	return fmt.Errorf("not implemented: exec in container")
}
