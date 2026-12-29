#!/usr/bin/env bash
# Validate the image-factory handoff consumed by run-tests-with-image.sh.

read_free_image_result() {
  local result="$1"
  ruby -rjson -e '
    result = JSON.parse(File.read(ARGV[0]))
    abort "result schema must be 1" unless result["schema_version"] == 1
    abort "provider must be free" unless result.dig("provider", "id") == "free"
    features = result["features"]
    abort "APEX feature is missing" unless features.is_a?(Array) && features.include?("apex")
    image = result.dig("images", "database")
    abort "database image is missing" unless image.is_a?(Hash)
    image_name = image["image"]
    image_id = image["image_id"]
    abort "database image reference is invalid" unless image_name.is_a?(String) && !image_name.empty? && !image_name.match?(/[\r\n]/)
    abort "database image ID is invalid" unless image_id.is_a?(String) && image_id.match?(/\A[a-f0-9]{64}\z/)
    runtime = result.dig("runtime", "database")
    abort "database runtime contract is missing" unless runtime.is_a?(Hash)
    abort "oracle_pwd runtime secret is missing" unless runtime["required_secrets"] == ["oracle_pwd"]
    abort "Oracle Free data volume target is invalid" unless runtime.dig("volumes", "data") == "/opt/oracle/oradata"
    sql = runtime.dig("endpoints", "sql")
    abort "Oracle Free SQL endpoint is invalid" unless sql == {"container_port" => 1521, "protocol" => "tcp"}
    puts image_name
    puts image_id
  ' "$result"
}
