#!/usr/bin/env ruby

require "csv"

module WanxiangBaseAcceptance
  class Invalid < StandardError; end
  FIXTURE = File.expand_path("fixtures/wanxiang_base.tsv", __dir__)
  COLUMNS = %w[classification keys expected max_rank].freeze
  CLASSIFICATIONS = {
    "names" => 10, "pronunciations" => 2, "migrated_phrases" => 2, "poetry" => 1,
  }.freeze
  TOP_N = 20
  MAXIMUM_QUERY_MS = 750

  def self.require!(value, message)
    raise Invalid, message unless value
  end

  def self.fixture
    require!(File.file?(FIXTURE) && !File.symlink?(FIXTURE), "missing or linked fixed fixture")
    text = File.read(FIXTURE, encoding: "UTF-8")
    require!(text.valid_encoding?, "invalid fixture encoding")
    table = CSV.parse(text.lines.reject { |line| line.start_with?("#") }.join,
                      headers: true, col_sep: "\t")
    require!(table.headers == COLUMNS, "fixture columns changed")
    rows = table.map(&:to_h)
    require!(rows.length == 15, "fixture must contain exactly 15 cases")
    classifications = rows.group_by { |row| row.fetch("classification") }.transform_values(&:length)
    require!(classifications == CLASSIFICATIONS, "fixture classifications changed")
    require!(rows.map { |row| row.fetch("keys") }.uniq.length == rows.length, "duplicate fixture keys")
    rows.each do |row|
      require!(row.fetch("keys").match?(/\A[a-z]+\z/), "invalid fixed full-pinyin keys")
      require!(row.fetch("expected").match?(/\A[^\x00-\x20\x7f]+\z/), "invalid fixed expected text")
      require!(row.fetch("max_rank") == "5", "fixed first-page rank contract changed")
    end
    rows
  end

  def self.parse_probe(text, rows)
    require!(text.valid_encoding? && text.end_with?("\n"), "invalid or truncated probe output")
    results = {}
    current = nil
    index = 0
    cold_ms = nil
    text.each_line do |raw|
      line = raw.delete_suffix("\n")
      require!(cold_ms.nil?, "output after final COLD_MS")
      case line
      when /\AINPUT\t(.+)\z/
        keys = Regexp.last_match(1)
        require!(current.nil? && index < rows.length, "extra or nested INPUT")
        require!(keys == rows.fetch(index).fetch("keys"), "missing, reordered or unexpected INPUT #{keys.inspect}")
        current = keys
        results[current] = []
      when "END"
        require!(current && !results.fetch(current).empty?, "END without a nonempty candidate result")
        current = nil
        index += 1
      when /\ACOLD_MS\t(0|[1-9][0-9]*)\z/
        require!(current.nil? && index == rows.length, "COLD_MS before all complete inputs")
        cold_ms = Integer(Regexp.last_match(1), 10)
        require!(cold_ms <= MAXIMUM_QUERY_MS, "query exceeded #{MAXIMUM_QUERY_MS} ms: #{cold_ms}")
      when /\AREJECT(?:\t|\z)/
        raise Invalid, "probe rejected #{current.inspect}: #{line}"
      when /\A(0|[1-9][0-9]*)\t(.+)\z/
        rank = Integer(Regexp.last_match(1), 10)
        candidate = Regexp.last_match(2)
        require!(current, "candidate outside an INPUT")
        require!(rank == results.fetch(current).length && rank < TOP_N, "noncontiguous or excessive candidate rank")
        require!(!candidate.strip.empty? && !candidate.match?(/[\x00-\x1f\x7f]/), "empty or malformed candidate text")
        results.fetch(current) << candidate
      else
        raise Invalid, "unknown probe output #{line.inspect}"
      end
    end
    require!(current.nil? && index == rows.length && !cold_ms.nil?, "missing END, input or COLD_MS")
    [results, cold_ms]
  end

  def self.verify_expectations(results, rows)
    failures = rows.map do |row|
      candidates = results.fetch(row.fetch("keys"))
      rank = candidates.index(row.fetch("expected"))
      next if rank && rank < Integer(row.fetch("max_rank"), 10)
      "#{row.fetch('classification')} #{row.fetch('keys')}: " \
        "expected #{row.fetch('expected').inspect} in first #{row.fetch('max_rank')}; " \
        "rank=#{rank ? rank + 1 : 'absent from top 20'}; now #{candidates.first(5).inspect}"
    end.compact
    require!(failures.empty?, failures.join("\n"))
  end

  def self.self_test(rows)
    blocks = rows.map { |row| "INPUT\t#{row.fetch('keys')}\n0\t#{row.fetch('expected')}\nEND\n" }
    valid = blocks.join + "COLD_MS\t0\n"
    results, = parse_probe(valid, rows)
    verify_expectations(results, rows)
    bad = {
      "missing cold" => blocks.join,
      "duplicate cold" => valid + "COLD_MS\t0\n",
      "early cold" => "COLD_MS\t0\n" + valid,
      "trailing junk" => valid + "unexpected\n",
      "rejected input" => valid.sub("END\n", "REJECT\trejected keys\nEND\n"),
      "empty candidate result" => valid.sub(/^0\t[^\n]+\n/, ""),
      "missing END" => valid.sub("END\n", ""),
      "rank gap" => valid.sub(/^0\t/, "1\t"),
      "negative rank" => valid.sub(/^0\t/, "-1\t"),
      "duplicate rank" => valid.sub("END\n", "0\tduplicate\nEND\n"),
      "more than 20 candidates" => valid.sub("END\n", (1..20).map { |rank| "#{rank}\textra\n" }.join + "END\n"),
      "wrong input" => valid.sub("INPUT\t#{rows.first.fetch('keys')}", "INPUT\tunlisted"),
      "reordered inputs" => ([blocks[1], blocks[0]] + blocks.drop(2)).join + "COLD_MS\t0\n",
      "missing input" => blocks.drop(1).join + "COLD_MS\t0\n",
      "extra input" => blocks.join + blocks.first + "COLD_MS\t0\n",
      "truncated output" => valid.delete_suffix("\n"),
      "candidate outside input" => "0\toutside\n" + valid,
      "candidate control character" => valid.sub(/^0\t/, "0\t\u0000"),
      "invalid cold" => valid.sub("COLD_MS\t0", "COLD_MS\t-1"),
      "slow query" => valid.sub("COLD_MS\t0", "COLD_MS\t751"),
    }
    bad.each do |name, output|
      begin
        parse_probe(output, rows)
      rescue Invalid
        next
      end
      raise Invalid, "parser self-test accepted #{name}"
    end
    first_key = rows.first.fetch("keys")
    expected = rows.first.fetch("expected")
    edge = results.transform_values(&:dup)
    edge[first_key] = Array.new(4) { |index| "other #{index}" } + [expected]
    verify_expectations(edge, rows)
    altered = results.transform_values(&:dup)
    altered.fetch(first_key)[0] = "wrong expected text"
    rank_six = results.transform_values(&:dup)
    rank_six[first_key] = Array.new(5) { |index| "other #{index}" } + [expected]
    {"missing expected candidate" => altered, "sixth-place expected candidate" => rank_six}.each do |name, candidates|
      begin
        verify_expectations(candidates, rows)
      rescue Invalid
        next
      end
      raise Invalid, "candidate oracle accepted #{name}"
    end
    puts "Wanxiang Base probe parser: PASS (#{bad.length} malformed-output cases; missing/rank-6 rejected; rank-5 accepted)"
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    rows = WanxiangBaseAcceptance.fixture
    case ARGV
    when ["--keys"]
      puts rows.map { |row| row.fetch("keys") }
    when ["--self-test"]
      WanxiangBaseAcceptance.self_test(rows)
    else
      raise WanxiangBaseAcceptance::Invalid, "usage: [--keys | --self-test | PROBE_OUTPUT]" unless ARGV.length == 1
      results, cold_ms = WanxiangBaseAcceptance.parse_probe(File.read(ARGV.fetch(0), encoding: "UTF-8"), rows)
      WanxiangBaseAcceptance.verify_expectations(results, rows)
      puts "Wanxiang Base full-pinyin acceptance: PASS (15 fixed cases; 4 classifications; cold #{cold_ms}ms)"
    end
  rescue WanxiangBaseAcceptance::Invalid, CSV::MalformedCSVError, KeyError, SystemCallError => error
    warn "verify_wanxiang_base: #{error.message}"
    exit 1
  end
end
