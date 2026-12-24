#!/usr/bin/env bash

set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "${repo_root}"

fail() {
  echo "verify_chinese_source_projection: $1" >&2
  exit 1
}

reviewed_dictionary="data/linnet/linnet_reviewed.dict.yaml"
source_patch="patches/rime-wanxiang-linnet-reviewed.patch"
[[ -f "${reviewed_dictionary}" && ! -L "${reviewed_dictionary}" ]] ||
  fail "the declarative reviewed dictionary is missing"
[[ -f "${source_patch}" && ! -L "${source_patch}" ]] ||
  fail "the exact Wanxiang source patch is missing"

if ! ruby -rjson -ryaml <<'RUBY'
lock = JSON.parse(File.read("upstreams.lock.json"))
wanxiang = lock.fetch("sources").fetch("rime_wanxiang")
contract = wanxiang.fetch("data_inputs").fetch("algebra")
source_path = File.join(wanxiang.fetch("submodule_path"), contract.fetch("path"))
local_path = "data/linnet/linnet_algebra.yaml"

raise "unsafe algebra source" unless File.file?(source_path) && !File.symlink?(source_path)
raise "unsafe Linnet algebra" unless File.file?(local_path) && !File.symlink?(local_path)

source = YAML.safe_load(
  File.read(source_path), permitted_classes: [], permitted_symbols: [], aliases: false
).fetch(contract.fetch("section"))
local = YAML.safe_load(
  File.read(local_path), permitted_classes: [], permitted_symbols: [], aliases: false
)
profiles = contract.fetch("profiles")
raise "profile set changed" unless local.keys == profiles.keys

header = File.readlines(local_path, encoding: "UTF-8").first(12).join
raise "local header lost canonical provenance" unless
  header.include?("wanxiang_algebra.yaml:/base") &&
    header.include?("upstreams.lock.json")
raise "local header duplicated a mutable commit" if
  header.match?(/\b[0-9a-f]{7,40}\b/)

full = local.fetch("full_pinyin")
selector_marker = /\Axform\/[ⅠⅡⅢⅣⅤⅥⅦⅧ]+\//
generic_single_tone = %q{derive/^(.).+(\d)$/$1$2/}
natural_single_key_a = %q{derive/^aa(\d)$/a/}
full_broad_tail_start = %q{derive/([qtpdjlxbnm])iao$/$1ioa/}
english_entity_projection = %q{xlit/ABCDEFGHIJKLMNOPQRSTUVWXYZ/abcdefghijklmnopqrstuvwxyz/}
upstream_ng = %q{xform/^ng(\d)/eng$1/}
compatible_ng = %q{derive/^ng(\d)$/eng$1/}
full_individual_omissions = [
  %q{abbrev/^ng(\d)/ng/},
  %q{erase/^ng(\d)/},
  %q{derive/([wrtpsdfghklzcbnm])eng$/$1wng/},
  %q{derive/([rtysdghklzcn])ong$/$1ogn/}
]
single_abbreviations = [
  %q{abbrev/^([qwrtypsdfghjklzxcbnm]).+$/$1/},
  %q{abbrev/^([qwrtypsdfghjklzxcbnm]).+(\d)$/$1$2/}
]

profiles.each do |local_name, source_name|
  source_profile = source.fetch(source_name)
  raise "unexpected upstream profile shape" unless source_profile.keys == ["__append"]
  source_rules = source_profile.fetch("__append")
  # Keep the pre-v18 ng alias; upstream now replaces it instead of deriving it.
  raise "#{local_name} ng normalization anchor changed" unless
    source_rules.count(upstream_ng) == 1
  source_rules = source_rules.map do |rule|
    rule == upstream_ng ? compatible_ng : rule
  end
  local_rules = local.fetch(local_name)
  raise "#{local_name} entity projection must be its final algebra rule" unless
    local_rules.last == english_entity_projection &&
      local_rules.count(english_entity_projection) == 1
  raise "selector marker leaked into #{local_name}" if
    local_rules.any? { |rule| rule.match?(selector_marker) }

  if local_name == "full_pinyin"
    source_without_marker = source_rules.drop(1)
    broad_tail_index = source_without_marker.index(full_broad_tail_start)
    raise "full-pinyin source selection anchor changed" unless broad_tail_index
    expected_source_rules = source_without_marker.first(broad_tail_index).reject do |rule|
      full_individual_omissions.include?(rule)
    end
    actual_source_rules = local_rules.select { |rule| source_rules.include?(rule) }
    raise "full-pinyin source selection drifted" unless
      actual_source_rules.sort == expected_source_rules.sort
    extra = local_rules.reject { |rule| source_rules.include?(rule) }
    raise "undeclared full-pinyin rule" unless
      extra == [%q{derive/^([jqxy])v/$1u/}, english_entity_projection]
    next
  end

  normalization_end = source_rules.index(%q{xform/^m(\d)/me$1/})
  raise "#{local_name} normalization anchor changed" unless normalization_end
  raise "#{local_name} normalization drifted" unless
    local_rules.first(normalization_end) == source_rules[1..normalization_end]
  required = source_rules.drop(1).reject { |rule| rule == generic_single_tone }
  raise "#{local_name} lost an upstream layout rule" unless
    required.all? { |rule| local_rules.include?(rule) }
  raise "#{local_name} gained an undeclared rule" unless
    local_rules.all? do |rule|
      source_rules.include?(rule) || full.include?(rule) ||
        (local_name == "ziranma" && rule == natural_single_key_a)
    end
  raise "Natural Code lost its reviewed single-key a shortcut" unless
    (local_name == "ziranma") == local_rules.include?(natural_single_key_a)
  raise "#{local_name} restored a broad single-character path" if
    local_rules.include?(generic_single_tone) ||
      single_abbreviations.any? { |rule| local_rules.include?(rule) }
end

references = Hash.new(0)
Dir.glob("data/linnet/linnet_zh*.schema.yaml").sort.each do |schema_path|
  File.read(schema_path, encoding: "UTF-8").scan(
    %r{linnet_algebra\.yaml:/([a-z_]+)}
  ) { |match| references[match.first] += 1 }
end
expected_references = profiles.keys.each_with_object({}) { |name, memo| memo[name] = 1 }
raise "schema/algebra projection changed" unless references == expected_references
RUBY
then
  fail "the Linnet algebra is not a declared projection of the locked Wanxiang base"
fi

for retired_path in \
  data/chinese/customizations.yaml \
  data/linnet/duo_overrides.dict.yaml \
  scripts/chinese/build_dictionary.py \
  scripts/chinese/update_upstreams.py \
  scripts/chinese/upstream_update_gate.py \
  scripts/chinese/verify_generated.py; do
  [[ ! -e "${retired_path}" && ! -L "${retired_path}" ]] ||
    fail "a retired Chinese composition owner returned: ${retired_path}"
done

generated_root="data/chinese/generated"
[[ ! -L "${generated_root}" && \
   ( ! -e "${generated_root}" || -d "${generated_root}" ) ]] ||
  fail "the retired generated Chinese root is unsafe"
if [[ -d "${generated_root}" ]] &&
    find "${generated_root}" -mindepth 1 \( -type f -o -type l \) \
      -print -quit | grep -q .; then
  fail "a generated Chinese dictionary truth returned"
fi

if rg -n '"(delta_dictionaries|longtail_dictionary)"' \
    upstreams.lock.json scripts/upstream-sync tests/verify_product.sh; then
  fail "the retired generated rime-ice delta owners returned"
fi

dictionary_imports() {
  awk '
    /^import_tables:/ { reading = 1; next }
    reading && /^  - / { print $2; next }
    reading { exit }
  ' "$1"
}

expected_wanxiang_core=$'linnet_reviewed\nlinnet_english_entities\ndicts/zi\ndicts/jichu\ndicts/cuoyin\ndicts/duoyin\ndicts/diming'
expected_core="${expected_wanxiang_core}"$'\ndicts/ext'
expected_complete="${expected_wanxiang_core}"$'\ndicts/shici\ndicts/yixue\ndicts/huaxue\ndicts/yaopin\ndicts/mingren\ndicts/yiren\ndicts/wuzhong\ndicts/taifeng\ndicts/fangyan\ndicts/legacy_names\ndicts/ext'
[[ "$(dictionary_imports data/linnet/linnet_zh.dict.yaml)" == "${expected_core}" ]] ||
  fail "the Core dictionary does not import the canonical direct tables"
[[ "$(dictionary_imports data/linnet/linnet_zh_full.dict.yaml)" == "${expected_complete}" ]] ||
  fail "the Complete dictionary does not import the canonical direct tables"

scratch="$(mktemp -d /private/tmp/linnet-chinese-source-test.XXXXXX)"
cleanup() {
  local status=$?
  trap - EXIT HUP INT TERM
  if [[ "${scratch}" != /private/tmp/linnet-chinese-source-test.?????? ||
        ! -d "${scratch}" || -L "${scratch}" ]]; then
    echo "verify_chinese_source_projection: refusing unsafe cleanup: ${scratch}" >&2
    exit 1
  fi
  find "${scratch}" -depth -delete
  exit "${status}"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

mkdir -p "${scratch}/dicts"
base_tables=(zi jichu cuoyin duoyin diming mingren yiren)
supplemental_tables=(shici yixue huaxue yaopin wuzhong taifeng fangyan)
wanxiang_data_root="$(scripts/fetch-wanxiang-dictionaries --verify-only \
  "${repo_root}/upstreams.lock.json" "${repo_root}/data/chinese/cache/wanxiang-data")" ||
  fail "the locked Wanxiang supplemental cache does not verify"
ruby -rjson -rdigest - "${wanxiang_data_root}" <<'RUBY' || fail "the supplemental cache diverges from its independent source contract"
lock = JSON.parse(File.read("upstreams.lock.json"))
base = lock.fetch("sources").fetch("rime_wanxiang").fetch("data_inputs")
abort "Base core ownership changed" unless base.fetch("core_dictionaries") ==
  %w[zi jichu cuoyin duoyin diming].map { |table| "dicts/#{table}.dict.yaml" }
abort "Base professional ownership changed" unless base.fetch("professional_dictionaries") ==
  %w[mingren yiren].map { |table| "dicts/#{table}.dict.yaml" }
source = lock.fetch("sources").fetch("rime_wanxiang_data")
commit = source.fetch("commit")
abort "invalid supplemental source commit" unless commit.match?(/\A[0-9a-f]{40}\z/)
expected_root = File.expand_path(File.join("data/chinese/cache/wanxiang-data", commit))
root = ARGV.fetch(0)
abort "supplemental cache root changed" unless File.expand_path(root) == expected_root &&
  File.directory?(root) && !File.symlink?(root)
abort "supplemental source attribution changed" unless source.fetch("repository") ==
  "https://github.com/amzxyz/rime-wanxiang-data.git" && source.fetch("declared_license") == "CC-BY-4.0"
abort "supplemental cache inventory changed" unless
  Dir.children(root).sort == %w[LICENSE LICENSE-SCOPE.md dicts].sort &&
  File.directory?(File.join(root, "dicts")) && !File.symlink?(File.join(root, "dicts"))
entries = source.fetch("dictionaries")
abort "supplemental table set changed" unless entries.map { |entry| entry.fetch("path") } ==
  %w[shici yixue huaxue yaopin wuzhong taifeng fangyan].map { |table| "dicts/#{table}.dict.yaml" }
abort "supplemental dictionary inventory changed" unless
  Dir.children(File.join(root, "dicts")).sort == entries.map { |entry| File.basename(entry.fetch("path")) }.sort
entries.each do |entry|
  path = File.join(root, entry.fetch("path"))
  abort "supplemental source is missing, linked or changed: #{entry.fetch('path')}" unless
    File.file?(path) && !File.symlink?(path) && File.size(path) == entry.fetch("bytes") &&
    Digest::SHA256.file(path).hexdigest == entry.fetch("sha256")
end
{
  "LICENSE" => ["license_path", "license_sha256"],
  "LICENSE-SCOPE.md" => ["license_scope_path", "license_scope_sha256"],
}.each do |cache_name, (path_key, digest_key)|
  path = File.join(root, cache_name)
  tracked = source.fetch(path_key)
  abort "supplemental license or scope changed: #{cache_name}" unless
    File.file?(path) && !File.symlink?(path) && File.file?(tracked) && !File.symlink?(tracked) &&
    File.binread(path) == File.binread(tracked) && Digest::SHA256.file(path).hexdigest == source.fetch(digest_key)
end
RUBY
for source_kind in base supplemental; do
  case "${source_kind}" in
    base)
      source_root=upstreams/rime-wanxiang
      source_tables=("${base_tables[@]}")
      ;;
    supplemental)
      source_root="${wanxiang_data_root}"
      source_tables=("${supplemental_tables[@]}")
      ;;
  esac
  for table in "${source_tables[@]}"; do
    source="${source_root}/dicts/${table}.dict.yaml"
    [[ -f "${source}" && ! -L "${source}" ]] ||
      fail "locked ${source_kind} Wanxiang source is missing or unsafe: ${table}"
    cp -X "${source}" "${scratch}/dicts/"
  done
done
patch --batch --forward --fuzz=0 -s -d "${scratch}" -p1 < "${source_patch}" ||
  fail "the reviewed source patch does not apply exactly"

# Retain the historical wrong readings even after upstream fixes them. Four
# phrases replaced gēng wéi with gèng wèi, and still need gèng wéi.
# Compare every projected byte against an independent ledger-only removal so a
# rebased patch cannot silently modify unrelated readings, weights or metadata.
ruby -rcsv -rdigest - "${scratch}" "${wanxiang_data_root}" <<'RUBY' || fail "the reviewed patch changed more than accepted wrong-code rows"
scratch, supplemental_root = ARGV
rows = CSV.read("data/chinese/overrides/reviewed_pronunciations.tsv",
                headers: true, col_sep: "\t").select { |row| row["source"] == "wanxiang" }
abort "the pronunciation ledger changed" unless rows.length == 46
retired = rows.to_h { |row| [[row["text"], row["current_code"]], row["corrected_code"]] }
abort "the pronunciation ledger contains duplicate bad pairs" unless retired.length == rows.length
corrected_pairs = rows.to_h { |row| [[row["text"], row["corrected_code"]], row["text"]] }
abort "reviewed pronunciation targets changed" unless corrected_pairs.length == 42
upstream_owned = %w[乂 更深处 更为高效 更为重要]
changed_tone = %w[更为安全 更为方便 更为普遍 更为有效]
source_tables = {
  "upstreams/rime-wanxiang" => %w[zi jichu cuoyin duoyin diming mingren yiren],
  supplemental_root => %w[shici yixue huaxue yaopin wuzhong taifeng fangyan],
}
removed = Hash.new(0)
corrected = Hash.new(0)
source_tables.each do |root, tables|
  tables.each do |table|
    expected = Digest::SHA256.new
    expected_bytes = 0
    File.foreach(File.join(root, "dicts", "#{table}.dict.yaml"), encoding: "UTF-8") do |line|
      abort "invalid source encoding: #{table}" unless line.valid_encoding?
      fields = line.chomp.split("\t", 3)
      pair = fields.first(2)
      if corrected_pairs.key?(pair) && %w[zi jichu cuoyin duoyin diming].include?(table)
        corrected[corrected_pairs.fetch(pair)] += 1
      end
      if retired.key?(pair)
        removed[pair] += 1
        next
      end
      expected.update(line)
      expected_bytes += line.bytesize
    end
    actual = File.join(scratch, "dicts", "#{table}.dict.yaml")
    abort "undeclared source patch change: #{table}" unless
      File.size(actual) == expected_bytes && Digest::SHA256.file(actual).hexdigest == expected.hexdigest
  end
end
rows.each do |row|
  pair = [row["text"], row["current_code"]]
  superseded = upstream_owned.include?(row["text"]) ||
    (changed_tone.include?(row["text"]) && row["current_code"].start_with?("gēng wéi "))
  expected_count = superseded ? 0 : 1
  abort "reviewed wrong-code source moved or changed: #{row['text']}" unless
    removed[pair] == expected_count
end
abort "corrected Base readings lost or duplicated" unless corrected == upstream_owned.to_h { |word| [word, 1] }
abort "the current patch must remove exactly 38 bad rows" unless removed.values.sum == 38
puts "reviewed source patch: PASS (46 retired readings; 38 exact removals; 4 Base-owned corrections)"
RUBY

[[ -d data/plum/dicts && ! -L data/plum/dicts ]] ||
  fail "the staged Chinese dictionary directory is missing or unsafe"
expected_staged_tables="$(printf '%s.dict.yaml\n' \
  "${base_tables[@]}" "${supplemental_tables[@]}" legacy_names ext | LC_ALL=C sort)"
actual_staged_tables="$(find data/plum/dicts -mindepth 1 -maxdepth 1 \
  -exec basename {} \; | LC_ALL=C sort)"
[[ "${actual_staged_tables}" == "${expected_staged_tables}" ]] ||
  fail "the staged dictionary inventory has a missing, extra or retired table"
for table in "${base_tables[@]}" "${supplemental_tables[@]}"; do
  staged="data/plum/dicts/${table}.dict.yaml"
  [[ -f "${staged}" && ! -L "${staged}" ]] ||
    fail "a staged dictionary is missing or linked: ${table}"
  cmp -s "${scratch}/dicts/${table}.dict.yaml" "${staged}" ||
    fail "a staged dictionary is not the exact reviewed source projection: ${table}"
done

# Upstream removed its old aggregate name table. Preserve only genuinely
# missing words as a Complete-only fallback: new source headwords always win,
# the exact locked old readings survive, and every nonzero old weight is capped
# at one. This oracle intentionally does not import the production projector.
legacy_root="$(scripts/fetch-wanxiang-dictionaries --legacy-names --verify-only \
  "${repo_root}/upstreams.lock.json" "${repo_root}/data/chinese/cache/wanxiang-names")" ||
  fail "the locked historical name source does not verify"
ruby -rjson -rdigest -ryaml -rset - "${legacy_root}" <<'RUBY' || fail "the low-weight name fallback diverges from its independent source oracle"
source = JSON.parse(File.read("upstreams.lock.json")).fetch("sources").fetch("rime_wanxiang")
legacy = source.fetch("legacy_name_dictionary")
root = ARGV.fetch(0)
commit = legacy.fetch("commit")
abort "invalid historical source identity" unless [commit, legacy.fetch("tree")].all? do |identifier|
  identifier.match?(/\A[0-9a-f]{40}\z/)
end
abort "historical names changed their official source or path" unless
  legacy.fetch("repository") == source.fetch("repository") &&
    legacy.fetch("path") == "dicts/renming.dict.yaml"
abort "historical cache root changed" unless
  File.expand_path(root) == File.expand_path(File.join("data/chinese/cache/wanxiang-names", commit)) &&
    File.directory?(root) && !File.symlink?(root)
raw = File.join(root, legacy.fetch("path"))
abort "historical name bytes differ from their independent lock" unless
  File.file?(raw) && !File.symlink?(raw) && File.size(raw) == legacy.fetch("bytes") &&
    Digest::SHA256.file(raw).hexdigest == legacy.fetch("sha256")
abort "historical dictionary license changed" unless
  legacy.fetch("license_sha256") == source.fetch("license_sha256") &&
    Digest::SHA256.file(File.join(source.fetch("submodule_path"), source.fetch("license_path"))).hexdigest ==
      legacy.fetch("license_sha256")

def each_name_or_source_row(path, strict: false)
  body = false
  File.foreach(path, encoding: "UTF-8") do |line|
    abort "invalid dictionary encoding: #{path}" unless line.valid_encoding?
    line = line.delete_suffix("\n")
    if line == "..."
      abort "repeated dictionary body marker: #{path}" if body
      body = true
      next
    end
    next unless body
    next if line.empty? || line.start_with?("#")
    fields = line.split("\t", -1)
    # Current Rime tables can omit their weight (e.g. 贝克). Only their exact
    # headwords matter here. The old source and generated fallback must retain
    # their strict, explicit numeric weights instead of inventing defaults.
    valid_columns = strict ? fields.length == 3 && fields[2].match?(/\A[0-9]+\z/) : fields.length >= 2
    abort "malformed dictionary row: #{path}" unless valid_columns &&
      !fields[0].empty? && !fields[1].empty?
    yield fields[0], fields[1], strict ? Integer(fields[2], 10) : nil
  end
  abort "dictionary body is missing: #{path}" unless body
end

original = []
each_name_or_source_row(raw, strict: true) { |text, code, weight| original << [text, code, weight] }
abort "historical raw name rows changed" unless original.length == 19_192 &&
  original.map { |text, code, _| [text, code] }.uniq.length == original.length
legacy_words = original.map(&:first).to_set
known = Set.new
%w[zi jichu cuoyin duoyin diming mingren yiren shici yixue huaxue yaopin wuzhong taifeng fangyan].each do |table|
  each_name_or_source_row("data/plum/dicts/#{table}.dict.yaml") do |text, _, _|
    known.add(text) if legacy_words.include?(text)
  end
end
expected = original.reject { |text, _, _| known.include?(text) }
  .map { |text, code, weight| [text, code, [weight, 1].min] }
# Base 18.4.2 now supplies these former fallback entries at normal weights.
promoted = %w[华光 吴裕泰 川久保玲 张一元 施可丰 李渡酒 柳宗理 武田制药 苏美达 许留山 赛诺菲 金万年 金凯德 金正大 金泰克 陈升号 马尔]
abort "missing-name acceptance count changed" unless expected.length == 18_083
abort "promoted names must come from current dictionaries" unless promoted.all? { |word| known.include?(word) }
projected_path = "data/plum/dicts/legacy_names.dict.yaml"
abort "name fallback is missing, linked or nonregular" unless
  File.file?(projected_path) && !File.symlink?(projected_path) && File.stat(projected_path).nlink == 1
header = YAML.safe_load(File.read(projected_path, encoding: "UTF-8").split("\n...\n", 2).first,
                        permitted_classes: [], permitted_symbols: [], aliases: false)
abort "name fallback header changed" unless header.keys.sort == %w[name sort use_preset_vocabulary version] &&
  header.fetch("name") == "legacy_names" && header.fetch("version") == "1" &&
    header.fetch("sort") == "by_weight" && header.fetch("use_preset_vocabulary") == false
actual = []
each_name_or_source_row(projected_path, strict: true) { |text, code, weight| actual << [text, code, weight] }
abort "name fallback changed reading/order/weight or replaced a new headword" unless actual == expected
zero_count = expected.count { |_, _, weight| weight.zero? }
abort "zero-frequency preservation proof became empty" unless zero_count.positive?
abort "name fallback lost zero-frequency rows" unless actual.count { |_, _, weight| weight.zero? } == zero_count
puts "historical name fallback: PASS (#{actual.length} missing names; #{known.length} new headwords win; #{zero_count} zero weights preserved; all other weights capped at one)"
RUBY

awk -F '\t' 'NR > 1 && $1 == "wanxiang" { print $2 "\t" $3 }' \
  data/chinese/overrides/reviewed_pronunciations.tsv |
  LC_ALL=C sort > "${scratch}/retired.tsv"
[[ "$(wc -l < "${scratch}/retired.tsv" | tr -d ' ')" == 46 ]] ||
  fail "the retired Wanxiang wrong-code set is not exactly 46 rows"

for table in "${base_tables[@]}" "${supplemental_tables[@]}"; do
  awk -F '\t' 'NF >= 2 { print $1 "\t" $2 }' \
    "${scratch}/dicts/${table}.dict.yaml"
done | LC_ALL=C sort > "${scratch}/patched-pairs.tsv"
comm -12 "${scratch}/retired.tsv" "${scratch}/patched-pairs.tsv" \
  > "${scratch}/residual-wrong-pairs.tsv"
[[ ! -s "${scratch}/residual-wrong-pairs.tsv" ]] ||
  fail "a reviewed wrong-code row remains after the exact source patch"

{
  # The four Base-owned corrections are available even without Extended.
  awk -F '\t' 'NR > 1 && $2 !~ /^(乂|更深处|更为高效|更为重要)$/ { print $2 "\t" $4 }' \
    data/chinese/overrides/reviewed_pronunciations.tsv
  awk -F '\t' 'NR > 1 { print $1 "\t" $2 }' \
    data/chinese/overrides/reviewed_rankings.tsv
} | LC_ALL=C sort -u > "${scratch}/expected-reviewed.tsv"
awk -F '\t' '
  $0 == "..." { body = 1; next }
  body && $0 !~ /^#/ && NF >= 3 { print $1 "\t" $2 }
' "${reviewed_dictionary}" | LC_ALL=C sort > "${scratch}/actual-reviewed.tsv"
[[ "$(wc -l < "${scratch}/actual-reviewed.tsv" | tr -d ' ')" == 53 ]] ||
  fail "the reviewed dictionary must contain exactly 53 local rows"
diff -u "${scratch}/expected-reviewed.tsv" "${scratch}/actual-reviewed.tsv" >/dev/null ||
  fail "the reviewed dictionary diverges from the accepted pronunciation/ranking ledgers"

for table in "${base_tables[@]}" "${supplemental_tables[@]}"; do
  rg -Fq "dicts/${table}.dict.yaml" scripts/stage-linnet-data ||
    fail "staging does not project the locked table: ${table}"
done
if rg -n '^  - dicts/(lianxiang|renming)$' data/linnet/linnet_zh*.dict.yaml; then
  fail "a retired upstream table returned to the current source projection"
fi
rg -Fq 'scripts/project-wanxiang-names' scripts/stage-linnet-data ||
  fail "staging does not use the reviewed historical name projector"
ice_extended_dictionary="upstreams/rime-ice/cn_dicts/ext.dict.yaml"
[[ -f "${ice_extended_dictionary}" && ! -L "${ice_extended_dictionary}" ]] ||
  fail "the locked rime-ice extended dictionary is missing"
[[ "$(rg -F -c 'cn_dicts/ext.dict.yaml' scripts/stage-linnet-data)" -eq 1 ]] ||
  fail "staging must project exactly one rime-ice Chinese supplement"
[[ -x scripts/project-rime-ice-ext ]] ||
  fail "the rime-ice external-format projector is missing or not executable"
projected_ext="${scratch}/dicts/ext.dict.yaml"
projector_report="$(scripts/project-rime-ice-ext \
  "${ice_extended_dictionary}" \
  upstreams/rime-wanxiang/dicts \
  "${projected_ext}" \
  100000)"
[[ "${projector_report}" == *" verified accepted; skipped "* ]] ||
  fail "the supplement projector did not report its verified-only boundary"
[[ -f data/plum/dicts/ext.dict.yaml && ! -L data/plum/dicts/ext.dict.yaml ]] &&
  cmp -s "${projected_ext}" data/plum/dicts/ext.dict.yaml ||
  fail "the staged rime-ice supplement is stale or differs from the exact projection"
! rg -Fq 'best_guess' scripts/project-rime-ice-ext ||
  fail "the supplement projector restored inferred multi-reading acceptance"
if rg -Fq $'希尔瓦娜斯\t' "${projected_ext}"; then
  fail "an ambiguous reviewed name leaked back into the automatic supplement"
fi
rg -Fq $'希尔瓦娜斯\txī ěr wǎ nà sī\t151' "${reviewed_dictionary}" ||
  fail "the reviewed name exception is missing from the declarative owner"
python3 - "${projected_ext}" <<'PY'
import importlib.machinery
import importlib.util
import sys
from collections import Counter, defaultdict
from pathlib import Path

projected_path = Path(sys.argv[1])
projector_path = Path("scripts/project-rime-ice-ext")
loader = importlib.machinery.SourceFileLoader("linnet_ext_projector", str(projector_path))
spec = importlib.util.spec_from_loader(loader.name, loader)
projector = importlib.util.module_from_spec(spec)
loader.exec_module(projector)

wanxiang_root = Path("upstreams/rime-wanxiang/dicts")
expected_core_tables = ("zi", "jichu", "cuoyin", "duoyin", "diming")
if projector.CORE_TABLES != expected_core_tables:
    raise SystemExit(f"supplement projector core ownership changed: {projector.CORE_TABLES}")
source_path = Path("upstreams/rime-ice/cn_dicts/ext.dict.yaml")
source_rows = list(projector.dictionary_rows(source_path))
source_texts = {text for _, text, _, _ in source_rows}
owned_texts = set()
core_weights = defaultdict(int)
for table in projector.CORE_TABLES:
    for _, text, code, weight in projector.dictionary_rows(
        wanxiang_root / f"{table}.dict.yaml"
    ):
        if text in source_texts:
            owned_texts.add(text)
        plain = " ".join(projector.tone_to_plain(code).split())
        core_weights[plain] = max(core_weights[plain], weight)

readings = projector.load_zi(wanxiang_root / "zi.dict.yaml")
source_status = {}
for _, text, code, _ in source_rows:
    if text in owned_texts:
        continue
    plain = " ".join(projector.tone_to_plain(code).split())
    resolved, status = projector.resolve_tones(text, plain, readings)
    source_status[(text, resolved)] = status

lengths = Counter()
admitted_statuses = Counter()
seen = set()
same_code_collisions = 0
projected_rows = {}
for _, text, code, weight in projector.dictionary_rows(projected_path):
    key = (text, code)
    if key in seen:
        raise SystemExit(f"duplicate projected row: {text}")
    seen.add(key)
    if text in owned_texts:
        raise SystemExit(f"projected supplement duplicated Wanxiang text: {text}")
    status = source_status.get(key)
    if status != "verified":
        raise SystemExit(f"projected supplement admitted non-verified input: {text}")
    admitted_statuses[status] += 1
    plain = " ".join(projector.tone_to_plain(code).split())
    core_weight = core_weights.get(plain)
    if core_weight is not None and weight >= core_weight:
        raise SystemExit(
            f"projected supplement can outrank Wanxiang for {plain}: "
            f"{text}={weight}, Wanxiang={core_weight}"
        )
    if core_weight is not None:
        same_code_collisions += 1
    lengths[len(text)] += 1
    projected_rows[text] = (code, weight)

if admitted_statuses != Counter({"verified": sum(lengths.values())}):
    raise SystemExit(f"projected supplement status mix changed: {admitted_statuses}")

# This is a reviewed value sample, not an inferred quality score. It keeps one
# real product row in every accepted length/rank stratum and across distinct
# domains so a large but low-value projection cannot satisfy the gate by count.
# Base 18.4.2 has a four-character median of 171. The cap is 17, so the
# science sample's raw weight of 100 projects to 5 with the same formula.
reviewed_samples = {
    "person": ("阿黛尔", "ā dài ěr", 12, 3),
    "science": ("飞行原理", "fēi xíng yuán lǐ", 5, 4),
    "medicine": ("阿尔茨海默", "ā ěr cí hǎi mò", 151, 5),
    "education": ("阿亨科技大学", "ā hēng kē jì dà xué", 163, 6),
    "technology": ("生成式人工智能", "shēng chéng shì rén gōng zhì néng", 163, 7),
}
for domain, (text, expected_code, expected_weight, expected_length) in reviewed_samples.items():
    actual = projected_rows.get(text)
    if actual != (expected_code, expected_weight) or len(text) != expected_length:
        raise SystemExit(
            f"reviewed {domain} supplement sample drifted: {text}={actual}"
        )
# v17.9.9 promotes this former supplement into the canonical core dictionary.
assert "阿贝尔奖" in owned_texts and "阿贝尔奖" not in projected_rows
assert any(text == "阿贝尔奖" and code == "ā bèi ěr jiǎng" and weight == 52
           for _, text, code, weight in projector.dictionary_rows(wanxiang_root / "jichu.dict.yaml"))
if {sample[2] for sample in reviewed_samples.values()} != {5, 12, 151, 163}:
    raise SystemExit("reviewed supplement samples lost a projected rank stratum")
if same_code_collisions < 4000:
    raise SystemExit(
        f"supplement/core collision proof became vacuous: {same_code_collisions}"
    )

minimums = {3: 18000, 4: 40000, 5: 25000, 6: 9000, 7: 4500}
for length, minimum in minimums.items():
    actual = (
        sum(count for row_length, count in lengths.items() if row_length >= 7)
        if length == 7
        else lengths[length]
    )
    if actual < minimum:
        raise SystemExit(
            f"verified supplement length stratum {length} has {actual}, expected {minimum}"
        )
print(
    "verified supplement quality: PASS "
    f"({sum(lengths.values())} rows; best_guess=0; unverified=0; "
    f"reviewed domains={len(reviewed_samples)}; "
    f"same-code floors={same_code_collisions}; "
    f"length strata {dict(sorted(lengths.items()))})"
)
PY
rg -Fq '"dicts/diming.dict.yaml", "dicts/ext.dict.yaml"' \
  sources/LinnetPackContract.swift ||
  fail "the Chinese pack contract does not own the projected supplement"
rg -Fq 'for name in zi jichu cuoyin duoyin diming ext; do' \
  package/stage_language_pack_sources ||
  fail "the Chinese pack staging owner omits the projected supplement"
ruby -e '
  source = File.binread("package/stage_language_pack_sources")
  standard = %q{verify_dictionary_root "${chinese}/linnet_zh.dict.yaml" \
  "${chinese}" "${english}" --}
  complete = %q{verify_dictionary_root "${extended}/linnet_zh_full.dict.yaml" \
  "${chinese}" "${english}" "${extended}" --}
  abort "Standard Chinese cannot resolve the English entity dictionary" unless
    source.include?(standard)
  abort "Complete Chinese cannot resolve the English entity dictionary" unless
    source.include?(complete)
' || fail "Chinese pack dictionary roots lost their cross-pack entity owner"
[[ "$(rg -F -c 'linnet_english_entities.dict.yaml' scripts/stage-linnet-data)" -ge 4 ]] ||
  fail "staging does not fingerprint, validate, copy, and inventory the English entities"
if rg -n $'^.{1,2}\t' "${projected_ext}"; then
  fail "the extended supplement admitted a one- or two-character row"
fi
if rg -n 'cn_dicts/(base|tencent|41448|8105|others)[.]dict[.]yaml' \
    scripts/stage-linnet-data data/linnet/linnet_zh*.dict.yaml; then
  fail "an undeclared rime-ice Chinese table entered the product graph"
fi
rg -Fq "${source_patch}" scripts/stage-linnet-data ||
  fail "staging does not apply the reviewed source patch"
rg -Fq "${reviewed_dictionary}" scripts/stage-linnet-data ||
  fail "staging does not project the reviewed dictionary"

if rg -n 'data/chinese/generated/(duo_zh_l[123]|professional)|duo_overrides' \
    action-build.sh action-install.sh scripts/stage-linnet-data \
    package/stage_language_pack_sources data/linnet/linnet_zh*.dict.yaml; then
  fail "a retired generated Chinese product path remains authoritative"
fi
if rg -n 'build_dictionary\.py|verify_generated\.py' \
    action-build.sh action-install.sh scripts/stage-linnet-data \
    package/stage_language_pack_sources; then
  fail "the Python Chinese composer remains on the Release/package path"
fi

current_authority_docs=(
  README.md
  CHANGELOG.md
  THIRD_PARTY_NOTICES.md
  package/WELCOME.md
  docs/product-acceptance.md
  docs/development.md
  docs/release.md
)
if rg -n 'rime-ice (contributes a generated|delta entries)|雾凇增量|build_dictionary\.py|verify_generated\.py|data/chinese/customizations\.yaml' \
    "${current_authority_docs[@]}"; then
  fail "current product authority still describes the retired Chinese composer"
fi

echo "verify_chinese_source_projection: PASS"
