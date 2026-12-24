#!/usr/bin/env bash

# SPDX-License-Identifier: GPL-3.0-or-later

set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
workflow="${repo_root}/.github/workflows/chinese-upstream-sync.yml"
reporter="${repo_root}/scripts/upstream-sync"
retired_relay="${repo_root}/.github/workflows/chinese-upstream-review.yml"
retired_duplicate_report="${repo_root}/.github/workflows/upstream-check.yml"

[[ ! -e "${retired_relay}" ]] || {
  echo "The retired Chinese update artifact relay still exists." >&2
  exit 1
}
[[ ! -e "${retired_duplicate_report}" ]] || {
  echo "The duplicate scheduled upstream report still exists." >&2
  exit 1
}
ruby -ryaml -e 'YAML.load_file(ARGV.fetch(0))' "${workflow}"
ruby -e '
  canonical = File.expand_path(ARGV.fetch(0))
  owners = Dir.glob(File.join(File.dirname(canonical), "*.{yml,yaml}"))
    .each_with_object({}) do |path, result|
      count = File.read(path).scan("ruby scripts/upstream-sync report").length
      result[File.expand_path(path)] = count if count.positive?
    end
  abort "scheduled upstream report owners: #{owners}" unless owners == {canonical => 1}
' "${workflow}"
ruby -ryaml -e '
  workflow = File.read(ARGV.fetch(0))
  abort "a persistent repository update cache returned" if
    workflow.include?("data/chinese/cache")
  abort "the retired artifact relay returned" if
    workflow.match?(/handoff|workflow_run|upload-artifact|download-artifact/)
  abort "a Python setup or Chinese composer returned to upstream monitoring" if
    workflow.match?(/setup-python|(?:^|\s)(?:python3|pip)(?:\s|$)|update_upstreams|verify_generated/)
  abort "the read-only monitor does not use the canonical lock reporter" unless
    workflow.scan("ruby scripts/upstream-sync report").length == 1
  abort "the monitor checkout is not exact enough to resolve locked tags" unless
    workflow.include?("fetch-depth: 0") && workflow.include?("submodules: false")
  abort "upstream monitoring regained repository mutation authority" if
    workflow.match?(/contents:\s*write|pull-requests:\s*write|git push|gh pr create/)
  abort "upstream issue synchronization must be restricted to main" unless
    workflow.match?(/issues:\s*write/) && workflow.include?("refs/heads/main") &&
    workflow.include?("zgat/ZIME") && workflow.include?("concurrency:")
  check = YAML.load_file(ARGV.fetch(0)).fetch("jobs").fetch("check").fetch("steps").last.fetch("run")
  abort "a failed report could change the upstream issue" unless
    check.lines.map(&:strip).last(2) == [
      %q{ruby scripts/upstream-sync report --issue-file "${report}"},
      %q{ruby scripts/sync-chinese-upstream-issue "${report}"}
    ] && check.start_with?("set -euo pipefail")
' "${workflow}"
ruby -e '
  reporter = File.read(ARGV.fetch(0))
  local_verifier = reporter[/def verify_local\(lock\).*?\nend/m]
  abort "the local verifier still depends on developer-only upstream tags" unless
    local_verifier && !local_verifier.include?("tag_ref")
  abort "the LTS asset still bypasses the remote release identity owner" unless
    reporter.include?("releases/tags/") &&
      reporter.include?("digest") &&
      reporter.include?("asset_id") &&
      reporter.include?("browser_download_url")
  abort "the upstream report still presents mutable release assets as unconditionally locked" if
    reporter.include?(%q{grammar.fetch("sha256")[0, 12], grammar.fetch("release"), "locked"})
' "${reporter}"

ruby "${repo_root}/tests/verify_github_release_redirects.rb"
ruby "${repo_root}/tests/verify_chinese_upstream_issue.rb"

echo "Chinese upstream workflow: PASS (read-only source checks and managed issue lifecycle)"
