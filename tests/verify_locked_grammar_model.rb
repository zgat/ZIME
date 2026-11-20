#!/usr/bin/env ruby
# SPDX-License-Identifier: GPL-3.0-or-later
require "digest"
require "fileutils"
require "json"
require "open3"
require "tmpdir"
require "yaml"

root = File.expand_path("..", __dir__)
helper = File.join(root, "scripts/fetch-locked-grammar-model")
checks = 0
installer = File.read(File.join(root, "action-install.sh"))
abort "build does not use the reviewed grammar transport" unless
  installer.include?('scripts/fetch-locked-grammar-model "${lock_file}" "${model_file}"')
{"commit-ci.yml" => 2, "pull-request-ci.yml" => 1, "release-ci.yml" => 1}.each do |workflow, count|
  document = YAML.load_file(File.join(root, ".github/workflows", workflow))
  steps = document.fetch("jobs").values.flat_map { |job| job.fetch("steps", []) }
    .select { |step| step["run"].to_s.include?("action-install.sh") }
  abort "#{workflow}: missing scoped read-only API token" unless steps.size == count &&
    steps.all? { |step| step.fetch("env", {})["GH_TOKEN"] == '${{ github.token }}' } &&
    document.fetch("permissions")["contents"] == "read"
end
Dir.mktmpdir("zime-grammar-fetch-", "/private/tmp") do |temporary|
  # Exercise the actual installer function without dependencies or a preexisting
  # build tree. The transport itself is covered independently below.
  download_owner = installer[/^fetch_grammar_model\(\) \(.*?^\)\n/m]
  abort "grammar download owner missing" unless download_owner
  cold = File.join(temporary, "cold-checkout")
  FileUtils.mkdir_p(File.join(cold, "scripts"))
  {"fetch-locked-grammar-model" => "#!/bin/bash\nprintf reviewed-model >\"$2\"\n",
   "verify-linnet-grammar-model" => "#!/bin/bash\ntest -f \"$1\"\n"}.each do |name, bytes|
    path = File.join(cold, "scripts", name)
    File.write(path, bytes)
    File.chmod(0o755, path)
  end
  invoke = "set -euo pipefail; project_root=\"$1\"; lock_file=fixture; " \
    "lmdg_model_name=wanxiang-lts-zh-hans.gram; cd \"$project_root\";\n" + download_owner +
    'fetch_grammar_model "$project_root/model-target"'
  out, err, result = Open3.capture3("bash", "-c", invoke, "cold-test", cold)
  abort "cold checkout did not create safe build staging: #{out}#{err}" unless result.success? &&
    File.binread(File.join(cold, "model-target")) == "reviewed-model" && Dir.children(File.join(cold, "build")).empty?
  checks += 1
  FileUtils.remove_entry(File.join(cold, "build"))
  linked = File.join(temporary, "linked-build")
  Dir.mkdir(linked)
  File.symlink(linked, File.join(cold, "build"))
  out, err, result = Open3.capture3("bash", "-c", invoke, "cold-test", cold)
  abort "linked build staging was used" if result.success? || !Dir.children(linked).empty?
  checks += 1
  bin = File.join(temporary, "bin")
  Dir.mkdir(bin)
  fake_curl = <<~'RUBY'
    #!/usr/bin/env ruby
    require "json"
    args = ARGV.dup
    options = {}
    headers = []
    url = nil
    config = ""
    until args.empty?
      arg = args.shift
      case arg
      when "--config"
        abort "unexpected curl config" unless args.shift == "-"
        config = STDIN.read
      when "--dump-header", "--output", "--write-out", "--proto", "--connect-timeout", "--max-time", "--max-redirs"
        options[arg] = args.shift
      when "-H" then headers << args.shift
      when /\Ahttps:\/\// then url = arg
      end
    end
    abort "no URL" unless url
    api = "https://api.github.com/repos/amzxyz/rime-wanxiang-data/releases/assets/777"
    mirror = "https://github.com/zgat/ZIME/releases/download/v0.1.26/wanxiang-lts-zh-hans.gram"
    storage = "https://release-assets.githubusercontent.com/fixture/model"
    auth = config.include?("Authorization:") || headers.any? { |h| h.start_with?("Authorization:") }
    abort "credential escaped API origin" if auth && url != api
    abort "unexpected test credential" if auth && !config.include?("Bearer offline-test-token")
    File.open(ENV.fetch("REQUEST_LOG"), "a") { |f| f.puts JSON.generate({url: url, authenticated: auth}) }
    scenario = ENV.fetch("SCENARIO", "redirect")
    code = 200
    location = nil
    body = "reviewed-model"
    if url == api
      abort "missing API binary header" unless headers.include?("Accept: application/octet-stream")
      if scenario == "missing" then code = 404; body = "missing"
      elsif scenario != "direct"
        code = 302
        location = scenario == "unsafe-redirect" ? "https://evil.example/model" : storage
        body = ""
      end
    elsif url == mirror
      if scenario == "mirror-fails" then code = 404; body = "missing"
      else code = 302; location = storage; body = ""
      end
    elsif url != storage
      abort "unexpected URL"
    end
    body = "reviewed-Model" if scenario == "bad-digest" && url == storage
    body = "small" if scenario == "bad-size" && url == storage
    Dir.mkdir(ENV.fetch("OUTPUT_PATH")) if scenario == "directory-race" && url == storage
    if options["--dump-header"]
      File.write(options.fetch("--dump-header"), "HTTP/1.1 #{code} fixture\r\n" +
        (location ? "Location: #{location}\r\n" : "") + "\r\n")
    end
    File.binwrite(options.fetch("--output"), body)
    print code if options["--write-out"]
  RUBY
  File.write(File.join(bin, "curl"), fake_curl, mode: "wx")
  File.chmod(0o755, File.join(bin, "curl"))
  payload = "reviewed-model"
  model = {
    "repository" => "https://github.com/amzxyz/rime-wanxiang-data.git",
    "release" => "LTS", "asset" => "wanxiang-lts-zh-hans.gram", "asset_id" => 777,
    "asset_api_url" => "https://api.github.com/repos/amzxyz/rime-wanxiang-data/releases/assets/777",
    "asset_download_url" => "https://github.com/amzxyz/rime-wanxiang-data/releases/download/LTS/wanxiang-lts-zh-hans.gram",
    "bytes" => payload.bytesize, "sha256" => Digest::SHA256.hexdigest(payload)
  }
  run_case = lambda do |name, scenario, source, success, expected_requests, token = "offline-test-token"|
    directory = File.join(temporary, name)
    Dir.mkdir(directory)
    lock = File.join(directory, "lock.json")
    output = File.join(directory, model.fetch("asset"))
    requests = File.join(directory, "requests.jsonl")
    File.write(lock, JSON.generate({"sources" => {"rime_lmdg_grammar" => source}}))
    out, err, result = Open3.capture3({"PATH" => "#{bin}:#{ENV.fetch('PATH')}",
      "SCENARIO" => scenario, "REQUEST_LOG" => requests, "OUTPUT_PATH" => output, "GH_TOKEN" => token,
      "GITHUB_TOKEN" => nil}, "bash", *(name == "tracing" ? ["-x"] : []), helper, lock, output)
    abort "#{name}: unexpected exit: #{out}#{err}" unless result.success? == success
    abort "#{name}: leaked credential" if (out + err).include?("offline-test-token")
    if success
      abort "#{name}: wrong payload" unless File.binread(output) == payload && File.stat(output).nlink == 1
    elsif scenario == "directory-race"
      abort "#{name}: wrote through raced directory" unless File.directory?(output) && Dir.children(output).empty?
    else
      abort "#{name}: failed download was published" if File.exist?(output) || File.symlink?(output)
    end
    observed = File.exist?(requests) ? File.readlines(requests).map { |line| JSON.parse(line) } : []
    abort "#{name}: unexpected HTTP inventory #{observed}" unless observed.size == expected_requests
    abort "#{name}: download scratch remained" unless Dir.glob(File.join(directory, ".grammar-download.*")).empty?
    checks += 1
    observed
  end
  observed = run_case.call("official-id", "redirect", model, true, 2)
  abort "API authentication was not scoped" unless observed.map { |r| r.fetch("authenticated") } == [true, false]
  run_case.call("public-direct", "direct", model, true, 1, nil)
  %w[missing unsafe-redirect bad-digest bad-size].each do |scenario|
    run_case.call(scenario, scenario, model, false, %w[bad-digest bad-size].include?(scenario) ? 2 : 1)
  end
  bad = model.merge("asset_api_url" => model.fetch("asset_api_url").sub("777", "778"))
  run_case.call("wrong-id-url", "redirect", bad, false, 0)
  mirrored = model.merge("mirror" => {"repository" => "https://github.com/zgat/ZIME.git",
    "release" => "v0.1.26", "asset" => model.fetch("asset"), "bytes" => model.fetch("bytes"),
    "sha256" => model.fetch("sha256"), "asset_download_url" =>
      "https://github.com/zgat/ZIME/releases/download/v0.1.26/wanxiang-lts-zh-hans.gram"})
  observed = run_case.call("published-mirror", "redirect", mirrored, true, 2)
  abort "published mirror bypassed" unless observed.first.fetch("url").start_with?("https://github.com/zgat/ZIME/") &&
    observed.none? { |r| r.fetch("authenticated") }
  run_case.call("mirror-no-fallback", "mirror-fails", mirrored, false, 1)
  bad = Marshal.load(Marshal.dump(mirrored))
  bad.fetch("mirror")["sha256"] = "b" * 64
  run_case.call("mismatched-mirror", "redirect", bad, false, 0)
  run_case.call("null-mirror", "redirect", model.merge("mirror" => nil), false, 0)
  run_case.call("directory-race", "directory-race", model, false, 2)
  run_case.call("tracing", "redirect", model, true, 2)
end
puts "Locked grammar model: PASS (#{checks} offline cases; exact official ID or published mirror, digest/size, no unsafe redirect or credential forwarding, no fallback)"
