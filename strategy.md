# Akash Actions Runner — Competitive Strategy & Business Case

## The Honest Competitive Picture

### Current Pricing Landscape (per minute, 2 vCPU standard runner)

| Provider | Cost/min | Free Tier | Your Code Runs On |
|----------|----------|-----------|-------------------|
| **GitHub Hosted** | $0.008 | 2,000 min/mo (Free plan) | GitHub's Azure VMs |
| **Blacksmith** | $0.004 | 3,000 min/mo | Their bare-metal gaming CPUs |
| **Depot** | $0.004 | — ($20/mo plan) | Their infrastructure |
| **WarpBuild** | $0.004 | — | Their infra or BYOC |
| **Ubicloud** | $0.0008 | ~1,250 min/mo | Open-source cloud on bare metal |
| **Akash Runner** | ~$0.001-0.002 | — | Decentralized provider marketplace |

**+ GitHub Platform Fee:** $0.002/min on ALL self-hosted runners (effective March 1, 2026). This applies equally to Blacksmith, Akash, and self-hosted setups.

### Where Akash Can and Can't Win

**Akash will NOT beat Blacksmith/Depot on speed.** That's the hard truth. Here's why:

- Blacksmith runs on dedicated bare-metal servers with high-clock gaming CPUs optimized for single-threaded CI workloads
- They persist Docker layer caches on NVMe drives across runs (40x faster Docker builds)
- They co-locate cache artifacts in the same datacenter (4x faster cache downloads)
- Akash runners land on random providers with cold caches every time

**Akash CAN beat everyone on cost.** The marketplace dynamics are powerful:

- Akash compute runs ~1/3 the cost of AWS/GCP/Azure (roughly 70-80% cheaper)
- The reverse auction model means providers compete on price
- For a 4 vCPU / 8GB workload, Akash could be $0.001-0.002/min vs Blacksmith's $0.008/min
- Only Ubicloud comes close on price, and they don't have a marketplace model

**Akash has unique differentiators nobody else offers:**

- Decentralization / no vendor lock-in
- Censorship resistance
- Pay in crypto (AKT/USDC)
- Permissionless — no approval process, no account signup with credit card
- Open-source, community governed

---

## Competitive Positioning: Don't Compete with Blacksmith — Complement It

The wrong strategy: "We're like Blacksmith but decentralized."
The right strategy: **"The cheapest CI runners in the world, powered by decentralized compute."**

### Target Segments (Where Akash Wins)

**1. Cost-Sensitive Developers & Startups**
- Teams spending $500-5,000/mo on CI who care more about cost than shaving 30 seconds off builds
- Indie developers and small teams where every dollar matters
- Open source projects that need more minutes than GitHub's free tier provides

**2. Web3/Crypto-Native Teams**
- Projects already in the Akash/Cosmos ecosystem
- Teams philosophically committed to decentralization
- Projects that NEED censorship-resistant infrastructure (think DeFi, privacy tools)
- Teams that want to pay for CI in crypto

**3. High-Volume, Low-Sensitivity Workloads**
- Nightly builds, batch test suites, scheduled CI runs
- Jobs where "it runs in 5 min vs 3 min" doesn't matter
- Teams running 100K+ minutes/month where even small per-minute savings compound

**4. GPU CI/ML Pipeline Workloads**
- This is potentially the killer use case
- Akash already has a GPU marketplace (H100s, A100s)
- Running ML model tests, GPU-accelerated builds, CUDA compilation
- No other CI runner provider offers decentralized GPU at these prices

### Segments to Avoid (Where Blacksmith Wins)

- Teams obsessed with CI speed (Blacksmith is purpose-built for this)
- Enterprise teams needing SLAs, SOC 2, dedicated support
- Teams with complex Docker layer caching needs
- Anything requiring <10 second runner pickup time

---

## Business Model: How Akash Network Earns from This

### Model 1: Open-Source Tool + Network Usage (Recommended to Start)

Build the Akash Actions Runner as a free, open-source tool. Every CI job that runs through it creates lease activity on the Akash network, driving:

**Direct Network Revenue:**
- Every lease generates transaction fees paid in AKT
- AKT payments to providers (4% fee to network) or USDC payments (20% fee)
- With the new BME model, spending is more predictable for tenants

**Indirect Network Value:**
- More leases = more network utilization = stronger AKT demand
- CI/CD creates high-frequency, recurring lease activity (builds trigger multiple times per day)
- Even small teams running 10,000 min/month = ~170 hours of compute leases per month

**Back-of-envelope impact:**
- If 1,000 organizations use Akash Runners at 10,000 min/month average
- That's 10 million minutes/month = 167,000 compute hours
- At ~$0.001-0.002/min, that's $10,000-20,000/month in lease payments flowing through the network
- More importantly: 10,000-30,000 new leases per month (vs Akash's current ~27,000/quarter)
- CI/CD alone could 3-4x Akash's lease volume

### Model 2: Managed Service (Phase 4+)

Once the open-source tool proves product-market fit, offer a managed "Akash CI" service:

**Pricing:**
- $0.002/min flat rate (50% cheaper than Blacksmith, matches Ubicloud)
- Free tier: 5,000 min/month (more generous than Blacksmith)
- Akash handles provider selection, caching, reliability

**Margin structure:**
- Charge tenant $0.002/min
- Pay Akash provider ~$0.0008-0.001/min
- Keep ~$0.001/min margin
- At scale (10M min/month): ~$10K/month revenue

**Key value-adds to justify managed pricing:**
- Smart provider selection (track reliability, prefer warm caches)
- Pre-warmed runner images on reliable providers
- Cache layer (S3-compatible or Akash persistent storage)
- Dashboard with cost tracking, job history, provider stats
- GitHub App for one-click setup

### Model 3: Provider-Side Revenue (Long-term)

Help providers optimize for CI workloads:
- "CI-optimized" provider certification
- Providers who run NVMe drives, high-clock CPUs get preferred routing
- Akash charges providers for the referral/matchmaking premium
- Creates a flywheel: better providers → faster CI → more tenants → more providers

---

## Strategic Flywheel for Akash Network

```
More CI tenants on Akash
        │
        ▼
More frequent leases (high-cadence, recurring)
        │
        ▼
Higher provider utilization & revenue
        │
        ▼
Attracts more/better providers
        │
        ▼
Lower prices via competition + better hardware
        │
        ▼
Even more attractive CI pricing
        │
        ▼
More CI tenants on Akash ◄─── (flywheel)
```

**Why CI/CD is uniquely good for Akash:**

1. **High frequency:** CI jobs trigger dozens of times per day per team. This is far more lease churn than "deploy a web app and leave it running for months." Each push to a PR = a new Akash lease.

2. **Ephemeral:** CI jobs are short-lived (2-15 min typically). This means more lease turnover, more transaction fees, and providers can serve more tenants per hour.

3. **Predictable workloads:** CI jobs have well-defined resource needs (CPU, RAM, storage). Providers can bid accurately. Less risk of resource mismatch.

4. **Natural scaling:** As companies grow, CI usage grows super-linearly (more devs × more PRs × more tests). This creates organic Akash network growth.

5. **Sticky:** Once a team's CI works on Akash runners, they don't switch unless something breaks. Low churn.

---

## Go-to-Market Plan

### Phase 1: "It Works" (Weeks 1-4)
- Ship the open-source tool with manual Akash deployment
- Record a demo video: "I ran GitHub Actions on decentralized compute"
- Post to Akash Discord, submit to awesome-akash
- Write a blog post for the Akash blog

### Phase 2: "It's Easy" (Weeks 4-8)
- Ship the automated controller (Scale Set Client integration)
- One-command setup: `akash-runner install --github-org=myorg`
- Benchmark against GitHub hosted runners (publish cost comparison)
- Submit Akash governance proposal for ecosystem funding

### Phase 3: "It's Fast Enough" (Weeks 8-16)
- Implement caching strategy (provider affinity + persistent storage)
- Benchmark against Blacksmith (be honest about speed, emphasize cost)
- Launch on Product Hunt / Hacker News
- Target web3 projects first (natural alignment)
- Run Akash Network's own CI on it (dogfood)

### Phase 4: "It's a Product" (Months 4-6)
- GitHub App for one-click install
- Dashboard (costs, jobs, provider stats)
- Managed service option
- GPU runner support (ML/AI CI workloads)
- Conference talks: "Decentralized CI/CD" at KubeCon, GitHub Universe

### Marketing Angles

**For developers (bottom-up):**
- "Run CI for $0.002/min. Decentralized. One line change."
- Side-by-side cost calculator vs GitHub/Blacksmith
- "Pay for CI in crypto. No credit card required."

**For Akash community (ecosystem growth):**
- "CI/CD could 3-4x Akash's lease volume"
- Every developer who uses this becomes an Akash tenant
- Bridge from Web2 developers to Web3 infrastructure

**For web3 teams (philosophical):**
- "Your code shouldn't depend on Microsoft's cloud"
- "Censorship-resistant CI for censorship-resistant apps"
- "Fully decentralized stack: code on GitHub, build on Akash, deploy on Akash"

---

## Risks to the Strategy

| Risk | Severity | Mitigation |
|------|----------|------------|
| Reliability too low for CI | **High** | Provider scoring, automatic retry, fallback to GH runners |
| Cold cache makes builds too slow | **High** | Provider affinity, pre-warmed images, external cache layer |
| Akash provider supply insufficient | Medium | CI jobs are small; existing providers can absorb this easily |
| AKT price volatility affects costs | Medium | BME model + USDC payments solve this |
| GitHub blocks/throttles self-hosted | Low | Scale Set Client is officially supported; GH earns $0.002/min |
| Blacksmith adds Akash as a backend | Low | Good outcome — Akash still earns lease fees |
| Security concerns (code on unknown infra) | Medium | mTLS, ephemeral runners, JIT tokens; transparent trust model |

---

## Bottom Line

**Is this a competitive advantage over Blacksmith?** Not on speed. But on cost, yes — significantly. And the decentralization angle opens a segment Blacksmith can't serve.

**Is this worth building for Akash Network?** Absolutely. CI/CD is one of the highest-frequency compute workloads in existence. Every software team in the world runs CI. Even capturing a tiny fraction of this market would meaningfully increase Akash's lease volume, provider revenue, and AKT demand. It also serves as the simplest possible on-ramp for Web2 developers to experience Akash — "change one line, save money on CI" is a much easier sell than "migrate your entire infrastructure to decentralized cloud."

**The GPU angle could be the real killer feature.** Nobody else offers decentralized GPU CI runners at Akash's price points. ML teams that need to run GPU tests in CI are a massively underserved market.


Inspired by: https://x.com/theo/status/2027505221686215029?s=20