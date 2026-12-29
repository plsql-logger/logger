#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GRANTS="$SCRIPT_DIR/../source/install/migrate_legacy_grants.sql"

ruby - "$GRANTS" <<'RUBY'
source = File.read(ARGV.fetch(0))
inventory = source.index("from user_tab_privs_made")
revoke_pos = source.index("execute immediate 'revoke '")

abort 'grant migration does not quote dictionary grantees' unless source.include?('dbms_assert.enquote_name')
abort 'grant migration does not preserve the PUBLIC keyword' unless source.include?("when r.grantee = 'PUBLIC' then 'PUBLIC'")
abort 'missing grant inventory' unless inventory && revoke_pos && inventory < revoke_pos
abort 'legacy DML does not imply READ' if source.match?(/grant read on/i)
abort 'grant migration still swallows errors' if source.match?(/when\s+others\s+then\s+null/im)
abort 'grant migration does not report a contextual hard failure' unless source.include?('Failed to migrate ')
RUBY

printf 'post-install contract test passed\n'
