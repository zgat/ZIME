#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
ruby - "${repo_root}" <<'RUBY'
require 'digest'
require 'fileutils'
require 'json'
require 'open3'
require 'tmpdir'

repo = ARGV.fetch(0)
scratch = Dir.mktmpdir('wanxiang-data-fetch.', File.join(repo, 'build'))
begin
  remote = File.join(scratch, 'remote')
  bin = File.join(scratch, 'bin')
  FileUtils.mkdir_p([File.join(remote, 'dicts'), bin, File.join(scratch, 'LICENSES')])
  tables = %w[fangyan huaxue shici taifeng wuzhong yaopin yixue]
  tables.each { |name| File.write(File.join(remote, 'dicts', "#{name}.dict.yaml"), "#{name}\tci ku\t10\n") }
  File.write(File.join(remote, 'LICENSE'), "Reviewed CC-BY-4.0 text\n")
  File.write(File.join(remote, 'LICENSE-SCOPE.md'), "Original dictionary data is CC-BY-4.0; programs excluded.\n")
  FileUtils.cp(File.join(remote, 'LICENSE'), File.join(scratch, 'LICENSES', 'data.txt'))
  FileUtils.cp(File.join(remote, 'LICENSE-SCOPE.md'), File.join(scratch, 'LICENSES', 'data-scope.md'))
  commit = 'a' * 40
  source = {
    'repository' => 'https://github.com/amzxyz/rime-wanxiang-data.git',
    'commit' => commit, 'tree' => 'b' * 40, 'declared_license' => 'CC-BY-4.0',
    'license_path' => 'LICENSES/data.txt', 'license_sha256' => Digest::SHA256.file(File.join(remote, 'LICENSE')).hexdigest,
    'license_scope_path' => 'LICENSES/data-scope.md',
    'license_scope_source_path' => 'LICENSE-SCOPE.md',
    'license_scope_sha256' => Digest::SHA256.file(File.join(remote, 'LICENSE-SCOPE.md')).hexdigest,
    'dictionaries' => tables.map do |name|
      path = "dicts/#{name}.dict.yaml"
      { 'path' => path, 'bytes' => File.size(File.join(remote, path)),
        'sha256' => Digest::SHA256.file(File.join(remote, path)).hexdigest }
    end
  }
  original = JSON.generate('sources' => { 'rime_wanxiang_data' => source })
  lock = File.join(scratch, 'lock.json')
  File.write(lock, original)
  mock = File.join(bin, 'curl')
  File.write(mock, <<'MOCK')
#!/usr/bin/env ruby
require 'json'
args = ARGV
abort 'curl config is not disabled' unless args.first == '-q'
abort 'redirect or credentials enabled' if (args & %w[-L --location --location-trusted --user --netrc --cookie --header -H]).any?
abort 'https restriction missing' unless args.include?('=https')
url = args.last
File.open(ENV.fetch('WANXIANG_TEST_CALLS'), 'a') { |file| file.puts(JSON.generate(args)) }
commit = ENV.fetch('WANXIANG_TEST_COMMIT')
slug = ENV.fetch('WANXIANG_TEST_SLUG', 'amzxyz/rime-wanxiang-data')
prefix = "https://raw.githubusercontent.com/#{slug}/#{commit}/"
abort 'unexpected source URL' unless url.start_with?(prefix)
relative = url.delete_prefix(prefix)
abort 'unsafe source path' if relative.include?('..')
mode_file = File.join(ENV.fetch('WANXIANG_TEST_REMOTE'), '.mode')
mode = File.exist?(mode_file) ? File.read(mode_file).strip : ''
dictionary_target = relative.include?('shici') || relative.include?('renming')
exit 7 if mode == 'failure' && dictionary_target
output = args.fetch(args.index('--output') + 1)
bytes = File.binread(File.join(ENV.fetch('WANXIANG_TEST_REMOTE'), relative))
bytes = bytes.tr('a-z', 'A-Z') if mode == 'corrupt' && dictionary_target
File.binwrite(output, bytes)
if mode == 'publication-race' && relative == 'LICENSE-SCOPE.md'
  race_target = File.read(File.join(ENV.fetch('WANXIANG_TEST_REMOTE'), '.race-target')).strip
  Dir.mkdir(race_target)
  File.write(File.join(ENV.fetch('WANXIANG_TEST_REMOTE'), '.race-inode'), File.stat(race_target).ino.to_s)
end
print(mode == 'redirect' ? '302' : '200')
MOCK
  File.chmod(0o755, mock)
  calls = File.join(scratch, 'calls.jsonl')
  env = { 'PATH' => "#{bin}:#{ENV.fetch('PATH')}", 'WANXIANG_TEST_REMOTE' => remote,
    'WANXIANG_TEST_CALLS' => calls, 'WANXIANG_TEST_COMMIT' => commit }
  script = File.join(repo, 'scripts/fetch-wanxiang-dictionaries')
  count = 0
  legacy_commit = 'c' * 40
  run = lambda do |parent, success: true, verify: false, network: false, legacy: false, reverse_flags: false|
    prior_calls = File.exist?(calls) ? File.readlines(calls).length : 0
    arguments = ['ruby', script]
    arguments << '--legacy-names' if legacy && !reverse_flags
    arguments << '--verify-only' if verify
    arguments << '--legacy-names' if legacy && reverse_flags
    selected_env = legacy ? env.merge('WANXIANG_TEST_COMMIT' => legacy_commit,
      'WANXIANG_TEST_SLUG' => 'amzxyz/rime-wanxiang') : env
    output, diagnostic, status = Open3.capture3(selected_env, *arguments, lock, parent)
    if success
      raise "fetch failed: #{diagnostic}" unless status.success?
      selected_commit = legacy ? legacy_commit : commit
      raise 'stdout contains more than cache path' unless output == "#{parent}/#{selected_commit}\n"
    else
      raise 'unsafe input unexpectedly passed' if status.success?
      raise 'failed fetch printed a cache root' unless output.empty?
    end
    actual_calls = File.exist?(calls) ? File.readlines(calls).length : 0
    raise 'offline verification or invalid cache contacted network' if !network && prior_calls != actual_calls
    count += 1
    [output, diagnostic]
  end
  parent = File.join(scratch, 'cache')
  run.call(parent, success: false, verify: true)
  raise 'verify-only created cache parent' if File.exist?(parent)
  run.call(parent, network: true)
  raise 'expected exactly nine downloads' unless File.readlines(calls).length == 9
  baseline = Dir.glob("#{parent}/**/*", File::FNM_DOTMATCH).sort
  run.call(parent, verify: true)
  run.call(parent)
  raise 'cache hit contacted network' unless File.readlines(calls).length == 9
  raise 'verify changed cache' unless Dir.glob("#{parent}/**/*", File::FNM_DOTMATCH).sort == baseline
  destination = File.join(parent, commit)
  table = File.join(destination, 'dicts', 'shici.dict.yaml')
  saved = File.binread(table)
  File.write(table, saved.tr('a-z', 'A-Z'))
  run.call(parent, success: false)
  raise 'invalid cache was overwritten' unless File.binread(table) == saved.tr('a-z', 'A-Z')
  File.write(table, saved)
  FileUtils.mv(table, "#{scratch}/missing-table")
  run.call(parent, success: false, verify: true)
  FileUtils.mv("#{scratch}/missing-table", table)
  extra = File.join(destination, '.unexpected')
  File.write(extra, 'extra')
  run.call(parent, success: false)
  File.delete(extra)
  FileUtils.mv(table, "#{scratch}/saved-table")
  File.symlink("#{scratch}/saved-table", table)
  run.call(parent, success: false, verify: true)
  File.delete(table)
  FileUtils.mv("#{scratch}/saved-table", table)
  external_table = File.join(scratch, 'hardlinked-table')
  FileUtils.mv(table, external_table)
  File.link(external_table, table)
  run.call(parent, success: false, verify: true)
  File.delete(table)
  FileUtils.mv(external_table, table)
  scope = File.join(destination, 'LICENSE-SCOPE.md')
  FileUtils.mv(scope, File.join(scratch, 'missing-scope'))
  run.call(parent, success: false)
  FileUtils.mv(File.join(scratch, 'missing-scope'), scope)
  saved_scope = File.binread(scope)
  File.write(scope, saved_scope.tr('a-z', 'A-Z'))
  run.call(parent, success: false, verify: true)
  File.write(scope, saved_scope)
  FileUtils.mv(File.join(destination, 'dicts'), File.join(scratch, 'real-dicts'))
  File.symlink(File.join(scratch, 'real-dicts'), File.join(destination, 'dicts'))
  run.call(parent, success: false)
  File.delete(File.join(destination, 'dicts'))
  FileUtils.mv(File.join(scratch, 'real-dicts'), File.join(destination, 'dicts'))
  alias_parent = File.join(scratch, 'cache-alias')
  File.symlink(parent, alias_parent)
  run.call(alias_parent, success: false)
  run.call(File.join(alias_parent, 'nested'), success: false)
  FileUtils.mv(destination, File.join(scratch, 'saved-cache'))
  File.symlink(File.join(scratch, 'saved-cache'), destination)
  run.call(parent, success: false)
  File.delete(destination)
  FileUtils.mv(File.join(scratch, 'saved-cache'), destination)
  mutated = JSON.parse(original)
  mutated['sources']['rime_wanxiang_data']['commit'] = 'c' * 40
  File.write(lock, JSON.generate(mutated))
  run.call(parent, success: false, verify: true)
  ['../bad', 'A' * 40, 'a' * 39].each do |bad|
    mutated['sources']['rime_wanxiang_data']['commit'] = bad
    File.write(lock, JSON.generate(mutated))
    run.call(parent, success: false)
  end
  File.write(lock, original)
  %w[redirect corrupt failure].each do |mode|
    File.write(File.join(remote, '.mode'), mode)
    failing_parent = File.join(scratch, "#{mode}-cache")
    run.call(failing_parent, success: false, network: true)
    raise 'failed download published or leaked temporary directory' unless Dir.children(failing_parent).empty?
    run.call(parent, verify: true)
  end
  File.delete(File.join(remote, '.mode'))
  race_parent = File.join(scratch, 'publication-race-cache')
  race_target = File.join(race_parent, commit)
  File.write(File.join(remote, '.mode'), 'publication-race')
  File.write(File.join(remote, '.race-target'), race_target)
  run.call(race_parent, success: false, network: true)
  race_inode = File.read(File.join(remote, '.race-inode')).to_i
  raise 'atomic publication replaced another directory' unless File.stat(race_target).ino == race_inode && Dir.empty?(race_target)
  raise 'atomic publication leaked temporary directory' unless Dir.children(race_parent) == [commit]
  File.delete(File.join(remote, '.mode'))
  tracked_license = File.join(scratch, 'LICENSES', 'data.txt')
  saved_license = File.binread(tracked_license)
  File.write(tracked_license, 'changed tracked license')
  run.call(parent, success: false, verify: true)
  File.write(tracked_license, saved_license)
  FileUtils.mv(tracked_license, File.join(scratch, 'tracked-license-save'))
  File.symlink(File.join(scratch, 'tracked-license-save'), tracked_license)
  run.call(parent, success: false)
  File.delete(tracked_license)
  FileUtils.mv(File.join(scratch, 'tracked-license-save'), tracked_license)
  %w[repository tree declared_license license_scope_source_path].each do |field|
    mutated = JSON.parse(original)
    mutated['sources']['rime_wanxiang_data'][field] = '../unsafe'
    File.write(lock, JSON.generate(mutated))
    run.call(parent, success: false)
  end
  mutated = JSON.parse(original)
  mutated['sources']['rime_wanxiang_data']['dictionaries'][0]['path'] = '../outside'
  File.write(lock, JSON.generate(mutated))
  run.call(parent, success: false)
  ['sha256', 'bytes'].each do |field|
    mutated = JSON.parse(original)
    mutated['sources']['rime_wanxiang_data']['dictionaries'][0][field] = field == 'bytes' ? 0 : 'd' * 64
    File.write(lock, JSON.generate(mutated))
    run.call(parent, success: false)
  end
  mutated = JSON.parse(original)
  mutated['sources']['rime_wanxiang_data']['dictionaries'].pop
  File.write(lock, JSON.generate(mutated))
  run.call(parent, success: false)
  File.write(lock, original)
  run.call(parent, verify: true)
  # Legacy names are a separate source owner, repository, snapshot and cache;
  # enabling them must not relax the seven-table current-data contract.
  legacy_relative = 'dicts/renming.dict.yaml'
  File.write(File.join(remote, legacy_relative), "旧姓名\tjiu xing ming\t23\n")
  base_root = File.join(scratch, 'upstreams', 'rime-wanxiang')
  FileUtils.mkdir_p(base_root)
  FileUtils.cp(File.join(remote, 'LICENSE'), File.join(base_root, 'LICENSE'))
  legacy_source = { 'repository' => 'https://github.com/amzxyz/rime-wanxiang.git',
    'commit' => legacy_commit, 'tree' => 'd' * 40, 'path' => legacy_relative,
    'bytes' => File.size(File.join(remote, legacy_relative)),
    'sha256' => Digest::SHA256.file(File.join(remote, legacy_relative)).hexdigest,
    'license_sha256' => source.fetch('license_sha256') }
  legacy_lock = JSON.parse(original)
  legacy_lock.fetch('sources')['rime_wanxiang'] = {
    'submodule_path' => 'upstreams/rime-wanxiang', 'license_path' => 'LICENSE',
    'declared_license' => 'CC-BY-4.0', 'license_sha256' => source.fetch('license_sha256'),
    'legacy_name_dictionary' => legacy_source }
  legacy_original = JSON.generate(legacy_lock)
  File.write(lock, legacy_original)
  legacy_parent = File.join(scratch, 'legacy-cache')
  run.call(legacy_parent, legacy: true, success: false, verify: true)
  raise 'legacy verify-only created cache' if File.exist?(legacy_parent)
  before_legacy_calls = File.readlines(calls).length
  run.call(legacy_parent, legacy: true, network: true)
  raise 'legacy snapshot must fetch exactly two files' unless File.readlines(calls).length == before_legacy_calls + 2
  run.call(legacy_parent, legacy: true, verify: true)
  run.call(legacy_parent, legacy: true, verify: true, reverse_flags: true)
  run.call(legacy_parent, legacy: true)
  legacy_root = File.join(legacy_parent, legacy_commit)
  legacy_table = File.join(legacy_root, legacy_relative)
  saved_legacy = File.binread(legacy_table)
  File.write(legacy_table, saved_legacy.tr('a-z', 'A-Z'))
  run.call(legacy_parent, legacy: true, success: false)
  raise 'legacy invalid cache was overwritten' unless File.binread(legacy_table) == saved_legacy.tr('a-z', 'A-Z')
  File.write(legacy_table, saved_legacy)
  FileUtils.mv(legacy_table, File.join(scratch, 'missing-legacy'))
  run.call(legacy_parent, legacy: true, success: false, verify: true)
  FileUtils.mv(File.join(scratch, 'missing-legacy'), legacy_table)
  File.write(File.join(legacy_root, 'LICENSE-SCOPE.md'), 'unreviewed addition')
  run.call(legacy_parent, legacy: true, success: false)
  File.delete(File.join(legacy_root, 'LICENSE-SCOPE.md'))
  FileUtils.mv(legacy_table, File.join(scratch, 'linked-legacy'))
  File.symlink(File.join(scratch, 'linked-legacy'), legacy_table)
  run.call(legacy_parent, legacy: true, success: false)
  File.delete(legacy_table)
  FileUtils.mv(File.join(scratch, 'linked-legacy'), legacy_table)
  { 'repository' => 'https://github.com/amzxyz/rime-wanxiang-data.git',
    'path' => 'dicts/shici.dict.yaml', 'sha256' => 'e' * 64,
    'license_sha256' => 'f' * 64, 'bytes' => 0 }.each do |field, bad|
    mutated = JSON.parse(legacy_original)
    mutated.fetch('sources').fetch('rime_wanxiang').fetch('legacy_name_dictionary')[field] = bad
    File.write(lock, JSON.generate(mutated))
    run.call(legacy_parent, legacy: true, success: false)
  end
  mutated = JSON.parse(legacy_original)
  mutated.fetch('sources').fetch('rime_wanxiang').fetch('legacy_name_dictionary')['commit'] = 'e' * 40
  File.write(lock, JSON.generate(mutated))
  run.call(legacy_parent, legacy: true, success: false, verify: true)
  File.write(lock, legacy_original)
  saved_base_license = File.binread(File.join(base_root, 'LICENSE'))
  File.write(File.join(base_root, 'LICENSE'), 'changed current Base license')
  run.call(legacy_parent, legacy: true, success: false, verify: true)
  File.write(File.join(base_root, 'LICENSE'), saved_base_license)
  %w[redirect corrupt failure].each do |mode|
    File.write(File.join(remote, '.mode'), mode)
    failing_parent = File.join(scratch, "legacy-#{mode}-cache")
    run.call(failing_parent, legacy: true, success: false, network: true)
    raise 'failed legacy download published or leaked files' unless Dir.children(failing_parent).empty?
  end
  File.delete(File.join(remote, '.mode'))
  saved_remote_license = File.binread(File.join(remote, 'LICENSE'))
  File.write(File.join(remote, 'LICENSE'), saved_remote_license.tr('a-z', 'A-Z'))
  failing_parent = File.join(scratch, 'legacy-license-cache')
  run.call(failing_parent, legacy: true, success: false, network: true)
  raise 'different historical license was accepted' unless Dir.children(failing_parent).empty?
  File.write(File.join(remote, 'LICENSE'), saved_remote_license)
  run.call(legacy_parent, legacy: true, verify: true)
  run.call(parent, verify: true)
  # Run the actual production dispatch block using macOS's Bash 3.2. In
  # particular, an empty array expanded under nounset must not break the normal
  # online branch before it even reaches the independently tested fetcher.
  installer = File.read(File.join(repo, 'action-install.sh'))
  dispatch = installer[/# The supplementary repository contains tools with a separate licensing scope\..*?(?=# Preserve the reviewed historical name data)/m]
  legacy_dispatch = installer[/# Preserve the reviewed historical name data.*?(?=# The accepted upstream digest)/m]
  raise 'missing unique production dictionary dispatch blocks' unless dispatch && legacy_dispatch &&
    installer.scan('# The supplementary repository contains tools with a separate licensing scope.').length == 1 &&
    installer.scan('# Preserve the reviewed historical name data').length == 1
  scheduler_root = File.join(scratch, 'scheduler')
  FileUtils.mkdir_p(File.join(scheduler_root, 'scripts'))
  scheduler_calls = File.join(scratch, 'scheduler-calls.jsonl')
  scheduler_helper = File.join(scheduler_root, 'scripts', 'fetch-wanxiang-dictionaries')
  File.write(scheduler_helper, <<'SCHEDULER')
#!/usr/bin/env ruby
require 'json'
File.open(ENV.fetch('WANXIANG_SCHEDULER_CALLS'), 'a') { |file| file.puts(JSON.generate(ARGV)) }
exit Integer(ENV.fetch('WANXIANG_SCHEDULER_EXIT'))
SCHEDULER
  File.chmod(0o755, scheduler_helper)
  [[false, dispatch], [true, legacy_dispatch]].each do |legacy_mode, production_block|
    [false, true].product([0, 23]).each do |offline, exit_code|
      File.delete(scheduler_calls) if File.exist?(scheduler_calls)
      scheduler_env = {
        'no_download' => offline ? '1' : nil,
        'WANXIANG_SCHEDULER_CALLS' => scheduler_calls,
        'WANXIANG_SCHEDULER_EXIT' => exit_code.to_s
      }
      program = "set -eu\nproject_root=\"$1\"\ncd \"${project_root}\"\n#{production_block}\nprintf 'scheduler-reached\\n'\n"
      output, diagnostic, status = Open3.capture3(scheduler_env,
        '/bin/bash', '-c', program, 'wanxiang-dispatch-test', scheduler_root)
      raise "production dispatch returned wrong exit status: #{diagnostic}" unless status.exitstatus == exit_code
      expected_output = exit_code.zero? ? "scheduler-reached\n" : ''
      raise 'production dispatch swallowed failure or skipped success' unless output == expected_output
      raise 'production dispatch did not invoke helper exactly once' unless File.exist?(scheduler_calls) &&
        File.readlines(scheduler_calls).length == 1
      cache_name = legacy_mode ? 'wanxiang-names' : 'wanxiang-data'
      expected_arguments = [File.join(scheduler_root, 'upstreams.lock.json'),
        File.join(scheduler_root, 'data/chinese/cache', cache_name)]
      expected_arguments.unshift('--verify-only') if offline
      expected_arguments.unshift('--legacy-names') if legacy_mode
      raise 'production dispatch selected wrong fetch mode or arguments' unless
        JSON.parse(File.read(scheduler_calls)) == expected_arguments
      count += 1
    end
  end
  puts "Wanxiang dictionary fetch: PASS (#{count} offline safety cases; fixed URLs, exact hashes, atomic cache)"
ensure
  FileUtils.remove_entry_secure(scratch) if scratch && File.directory?(scratch) && !File.symlink?(scratch)
end
RUBY
