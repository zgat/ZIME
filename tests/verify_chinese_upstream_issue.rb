#!/usr/bin/env ruby
# SPDX-License-Identifier: GPL-3.0-or-later
# Offline state transitions using the same API boundary as the scheduled job.
load File.expand_path("../scripts/sync-chinese-upstream-issue", __dir__)

module UpstreamIssue
  class << self
    attr_accessor :pages, :writes, :head

    def api(route, method: nil, payload: nil, paginate: false)
      if method
        writes << [route, method, payload]
        return {"number" => 1, "state" => payload.fetch(:state, "open")}
      end
      return {"object" => {"sha" => head}} if route == "repos/zgat/ZIME/git/ref/heads/main"
      raise "unexpected issue query" unless paginate && route.start_with?("repos/zgat/ZIME/issues?state=all&")
      pages
    end
  end
end

sha = "a" * 40
repo = "zgat/ZIME"
route = "repos/#{repo}/issues"
old = {"number" => 1, "user" => {"login" => "github-actions[bot]"},
       "state" => "open", "title" => "Chinese upstream update available",
       "body" => "upstream-sync: local lock and projections are valid\r\n\r\n# Linnet upstream report\r\n"}
ignored = [old.merge("user" => {"login" => "maintainer"}), old.merge("pull_request" => {}),
           old.merge("body" => "unmanaged"), old.merge("title" => "Chinese upstream update available now")]
stable = ["librime", "stable tag", "1.19.0", "1.19.0", "current"]
preview = ["squirrel", "preview branch", "abc", "def", "review only"]
change = ["rime_wanxiang", "stable tag", "v1", "v2", "review v2"]
branch = ["plum", "review branch", "aaa", "bbb", "review bbb"]
asset = ["grammar", "release asset", "c01", "c02", "review c02 (asset 42)"]
check = lambda do |rows, issues, method, head = sha|
  UpstreamIssue.pages = [ignored, issues]
  UpstreamIssue.writes = []
  UpstreamIssue.head = head
  begin
    UpstreamIssue.reconcile(rows, repo, sha)
    abort "invalid input accepted" if method == :reject
  rescue RuntimeError
    raise unless method == :reject
  end
  writes = UpstreamIssue.writes
  if method.is_a?(String)
    path = method == "POST" ? route : "#{route}/1"
    raise "unexpected write" unless writes.size == 1 && writes.first.take(2) == [path, method]
    writes.first.last
  else
    raise "unexpected mutation" unless writes.empty?
  end
end

check.call([stable, preview], [], nil)
created = check.call([stable, preview, change, branch, asset], [], "POST")
body = created.fetch(:body)
raise "bad issue title" unless created.fetch(:title) == old.fetch("title")
raise "preview or current source leaked" if body.include?("squirrel") || body.include?("librime")
[change, branch, asset].each { |r| raise "missing drift" unless body.include?(r.join(" | ")) }
updated = check.call([change, branch, asset, preview], [old], "PATCH")
raise "legacy migration failed" unless updated == {body: body}
managed = old.merge("body" => body)
check.call([change, branch, asset], [managed], nil)
raise "did not refresh issue" if check.call([branch], [managed], "PATCH")[:body] == body
closed = check.call([stable, preview], [old], "PATCH")
raise "resolution missing" unless closed[:state] == "closed" && closed[:state_reason] == "completed" &&
  closed[:body].include?(sha)
done = managed.merge("state" => "closed", "body" => closed.fetch(:body))
check.call([stable, preview], [done], nil)
raise "did not reopen original" unless check.call([change], [done], "PATCH")[:state] == "open"
check.call([stable], [old, managed], :reject)
check.call([], [old], :reject)
check.call([["invalid"]], [old], :reject)
check.call([stable], [old], :reject, "b" * 40)
puts "Chinese upstream issue: PASS (preview filter, create, migrate, refresh, unchanged, close, reopen, guards)"
