# AGENTS.md — loopWorker-for-go

Operating notes for any AI agent working in this repository, regardless of
client or IDE. Governance authority remains `AGENT-COLLABORATION-SPEC.md`
(H decides commits, tags, deletions, legal placeholders); this file only
summarizes what is already pre-approved and where the automation lives.

## Pre-approved by repo policy (run without asking)

Verification and build commands are considered safe and pre-authorized:

- `go build|vet|test|list|env|version ./...`, `go run ./<repo-local-pkg>`, `go tool cover`
- `make build|test|test-short|fast|test-race|cover|coverage-gate|fmt|fmt-check|vet|lint|check|hooks|fix|canvas-sync|boot-smoke|version|help`
- `npm ci|test|run lint|run build` (web/canvas), `npx oxlint`, `npx vitest`
- read-only git: `status|diff|log|show|rev-parse|branch|ls-files|describe|config --get`
- `golangci-lint`, `govulncheck`, `goreleaser check`, `actionlint`,
  `pwsh .release/build.ps1 -Task build|all|smoke`

This checkout includes `.claude/settings.json` as the command allowlist. If a
`.zcode/config.json` allowlist is added, keep it in sync with that file; verify
both when a change touches either allowlist.

## Never pre-approved (escalate to H, per SPEC §0/§3)

- destructive git (`commit|add|push|reset|checkout|clean|stash|rebase|merge`)
- deleting anything you did not create in this session
- network installs beyond the dependency manifests, publishing, tagging

## Automation entry points

- Git hooks (`.githooks/`, `core.hooksPath` set via `make hooks`):
  auto-DCO sign-off, staged-file gofmt, pre-push fast tier (`build + vet +
  go test -short`). Full gate runs in CI.
- `make fix` — auto-fix gofmt + lint findings. `make canvas-sync` — rebuild and
  sync the embedded UI in one command. `make test-short` — fast test tier.
- Dependabot PRs auto-merge minor/patch when CI is green
  (`.github/workflows/dependabot-automerge.yml`); majors and docker base
  images need a human.

## Network-restricted environments (firewall/VPN)

Machine-level mirrors remove the day-to-day need for VPN:
`go env -w GOPROXY=https://goproxy.cn,direct` and
`npm config set registry https://registry.npmmirror.com` (see CONTRIBUTING).
`govulncheck` (vuln.go.dev) and `git push/fetch` to GitHub still need VPN.
