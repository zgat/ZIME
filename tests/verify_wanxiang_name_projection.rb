#!/usr/bin/env ruby
require "fileutils"
require "tmpdir"
require_relative "test_process"

root = File.expand_path("..", __dir__)
script = File.join(root, "scripts/project-wanxiang-names")
Dir.mktmpdir("wanxiang-names-", File.join(root, "build")) do |scratch|
  directory = File.join(scratch, "dicts")
  FileUtils.mkdir_p(directory)
  tables = %w[zi jichu cuoyin duoyin diming mingren yiren shici yixue huaxue yaopin wuzhong taifeng fangyan]
  tables.each { |name| File.write(File.join(directory, "#{name}.dict.yaml"), "---\nname: #{name}\n...\n") }
  current = File.join(directory, "jichu.dict.yaml")
  File.open(current, "a") { |file| file.puts("已知\tyǐ zhī\t900\n改音\tgǎi yīn\t10\n缺省权重\tcode") }
  source = File.join(scratch, "renming.dict.yaml")
  original = "---\nname: renming\n...\n已知\tyǐ zhī\t9\n改音\told reading\t8\n缺省权重\told code\t2\n甲名\tjiǎ míng\t9999\n乙名\tyǐ míng\t0\n丙名\tbǐng míng\t1\n"
  File.write(source, original)
  output = File.join(scratch, "legacy_names.dict.yaml")
  count = 0
  run = lambda do |success, input = source, dictionaries = directory, target = output|
    _out, diagnostic, status = TestProcess.capture("ruby", script, input, dictionaries, target, timeout: 30)
    raise "projection status differs: #{diagnostic}" unless status.success? == success
    count += 1
  end
  run.call(true)
  expected = ["甲名\tjiǎ míng\t1", "乙名\tyǐ míng\t0", "丙名\tbǐng míng\t1"]
  raise "wrong exclusions, readings, order or weight cap" unless File.readlines(output, chomp: true).last(3) == expected
  before = File.binread(output)
  run.call(false)
  raise "existing output was overwritten" unless File.binread(output) == before
  File.unlink(output)
  bad_sources = ["", "甲名\tjiǎ míng\t9\n", "...\n甲名\tjiǎ míng\t-1\n", "...\n甲名\tjiǎ míng\tno\n",
    "...\n甲名\t\t1\n", "...\n甲名\tjiǎ míng\t1\n甲名\tjiǎ míng\t2\n", "...\n\xff\tcode\t1\n".b]
  bad_sources.each do |text|
    File.binwrite(source, text)
    run.call(false)
    raise "failed input published output" if File.exist?(output)
  end
  File.write(source, original)
  link = File.join(scratch, "input-link")
  File.symlink(source, link)
  run.call(false, link)
  table = File.join(directory, "fangyan.dict.yaml")
  saved = File.binread(table)
  File.unlink(table)
  run.call(false)
  File.symlink(source, table)
  run.call(false)
  File.unlink(table)
  File.binwrite(table, saved)
  File.symlink(source, output)
  run.call(false)
  raise "output symlink changed source" unless File.binread(source) == original.b
  File.unlink(output)
  parent_link = File.join(scratch, "dict-link")
  File.symlink(directory, parent_link)
  run.call(false, source, parent_link)
  File.write(table, "...\nbad row\n")
  run.call(false)
  raise "invalid current dictionary published output" if File.exist?(output)
  puts "Wanxiang legacy-name projection: PASS (#{count} cases; current heads win, cap 1, zero/readings/order retained; malformed/link/overwrite rejected)"
end
