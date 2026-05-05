#!/bin/sh
set -eu

ACTION="${1:-build}"
CONFIGURATION_NAME="${CONFIGURATION:-}"
FLUTTER_XCODE_BACKEND="${FLUTTER_ROOT}/packages/flutter_tools/bin/xcode_backend.sh"
PROD_DEFINE_FILE="${SRCROOT}/../dart_defines/prod.json"

run_prod_define_ruby() {
  /usr/bin/ruby - "$1" "$2" <<'RUBY'
require 'base64'
require 'json'

path = ARGV[0]
existing_raw = ARGV[1].to_s
existing_raw_entries = existing_raw.split(',')
existing_entries = existing_raw.split(',').map { |entry| entry.to_s.strip }.reject(&:empty?)

STDERR.puts("RUBY_ARG_FILE=#{path}")
STDERR.puts("RUBY_ARG_DART_DEFINES=#{existing_raw}")
STDERR.puts("RUBY_FILE_EXISTS=#{File.exist?(path)}")
STDERR.puts("RUBY_FILE_SIZE=#{File.exist?(path) ? File.size(path) : 'missing'}")
STDERR.puts("RUBY_EXISTING_RAW_ENTRY_COUNT=#{existing_raw_entries.length}")

data = JSON.parse(File.read(path))
STDERR.puts("RUBY_JSON_KEYS=#{data.is_a?(Hash) ? data.keys.join(',') : "non_hash:#{data.class}"}")
STDERR.puts("RUBY_EXISTING_DART_DEFINE_COUNT=#{existing_entries.length}")
abort("error: #{path} must be a JSON object") unless data.is_a?(Hash)

merged = {}
decoded_keys = []
prod_json_added_keys = []

existing_raw.split(',').reject(&:empty?).each do |encoded|
  encoded = encoded.to_s.strip
  next if encoded.empty?

  begin
    decoded = Base64.strict_decode64(encoded)
  rescue ArgumentError
    next
  end

  key, value = decoded.split('=', 2)
  next if key.nil? || value.nil? || key.empty?

  decoded_keys << key
  merged[key] = value
end

STDERR.puts("RUBY_EXISTING_DECODED_KEYS=#{decoded_keys.uniq.join(',')}")
STDERR.puts("RUBY_PROD_JSON_KEYS=#{data.keys.join(',')}")

data.each do |key, value|
  next if value.nil?

  string_value = value.to_s.strip
  next if string_value.empty?

  prod_json_added_keys << key.to_s
  merged[key.to_s] = string_value
end

STDERR.puts("RUBY_NEW_ENTRY_COUNT=#{prod_json_added_keys.length}")

missing = %w[ADMOB_BANNER_IOS].select { |key| merged[key].to_s.strip.empty? }
unless missing.empty?
  abort("error: Missing required keys in #{path}: #{missing.join(', ')}")
end

admob_value = merged['ADMOB_BANNER_IOS'].to_s.strip
admob_present = admob_value.empty? ? 'no' : 'yes'
admob_suffix =
  if admob_value.empty?
    'empty'
  else
    suffix = admob_value.length <= 4 ? admob_value : admob_value[-4, 4]
    "...#{suffix}"
  end

final_output_entries = merged.map { |key, value| Base64.strict_encode64("#{key}=#{value}") }
STDERR.puts("RUBY_FINAL_OUTPUT_ENTRY_COUNT=#{final_output_entries.length}")
STDERR.puts("RUBY_FINAL_OUTPUT_KEYS=#{merged.keys.join(',')}")

puts final_output_entries.join(',')
puts admob_suffix
puts admob_present
RUBY
}

case "${CONFIGURATION_NAME}" in
  Release|Release-*)
    if [ ! -f "${PROD_DEFINE_FILE}" ]; then
      echo "error: Missing ${PROD_DEFINE_FILE}. Create it from dart_defines/prod.example.json before Release/Archive/TestFlight builds." >&2
      exit 1
    fi

    echo "===== PROD DEFINE DIRECT RUBY START ====="
    if run_prod_define_ruby "${PROD_DEFINE_FILE}" "${DART_DEFINES:-}"; then
      DIRECT_RUBY_STATUS=0
    else
      DIRECT_RUBY_STATUS=$?
    fi
    echo "===== PROD DEFINE DIRECT RUBY END ====="
    echo "PROD_DEFINE_DIRECT_RUBY_STATUS=${DIRECT_RUBY_STATUS}"

    PROD_DEFINE_RESULT="$(
      run_prod_define_ruby "${PROD_DEFINE_FILE}" "${DART_DEFINES:-}"
    )"

    if [ -z "${PROD_DEFINE_RESULT}" ]; then
      echo "error: run_prod_define_ruby produced empty output. DART_DEFINES was not updated." >&2
      echo "error: Existing DART_DEFINES=${DART_DEFINES:-}" >&2
      exit 1
    fi

    export DART_DEFINES="$(printf '%s\n' "${PROD_DEFINE_RESULT}" | sed -n '1p')"
    ADMOB_SUFFIX="$(printf '%s\n' "${PROD_DEFINE_RESULT}" | sed -n '2p')"
    ADMOB_PRESENT="$(printf '%s\n' "${PROD_DEFINE_RESULT}" | sed -n '3p')"

    echo "===== PROD DEFINE RAW START ====="
    printf '%s\n' "${PROD_DEFINE_RESULT}"
    echo "===== PROD DEFINE RAW END ====="
    echo "PROD_DEFINE_RESULT line1=$(printf '%s\n' "${PROD_DEFINE_RESULT}" | sed -n '1p')"
    echo "PROD_DEFINE_RESULT line2=$(printf '%s\n' "${PROD_DEFINE_RESULT}" | sed -n '2p')"
    echo "PROD_DEFINE_RESULT line3=$(printf '%s\n' "${PROD_DEFINE_RESULT}" | sed -n '3p')"

    echo "===== PROD DEFINE CHECK START ====="
    echo "CONFIGURATION=${CONFIGURATION_NAME}"
    echo "PROD_DEFINE_FILE=${PROD_DEFINE_FILE}"
    echo "ADMOB_BANNER_IOS suffix=${ADMOB_SUFFIX:-empty}"
    echo "DART_DEFINES contains ADMOB_BANNER_IOS=${ADMOB_PRESENT:-no}"
    echo "===== PROD DEFINE CHECK END ====="

    echo "Using prod dart-defines from ${PROD_DEFINE_FILE} for ${CONFIGURATION_NAME}."
    ;;
esac

exec /bin/sh "${FLUTTER_XCODE_BACKEND}" "${ACTION}"
