# Check each callback separately. A duplicate recursive callback must not
# compensate for a missing strict-mode callback in the aggregate count.
{ sub(/[[:space:]]+$/, "") }
/^docs\/plugins\.md:[0-9]+$/ { section++; next }
/^(ORA-|PLS-|SP2-|Error report -)/ { failed=1 }
/^In Plugin$/ { calls[section]++; total++ }
/^p_rec\.id:/ {
  if (section != 3 || $0 !~ /^p_rec\.id: [1-9][0-9]*$/) failed=1
  ids++
}
/^Text:/ {
  if (section != 3 || $0 != "Text: hello") failed=1
  messages++
}
END {
  # Definition, registration, normal invocation, recursion, strict mode, removal.
  if (failed || section != 6 || total != 3 || calls[3] != 1 ||
      calls[4] != 1 || calls[5] != 1 || ids != 1 || messages != 1) {
    print "Unexpected plugin example output" > "/dev/stderr"
    exit 1
  }
  print "Plugin callback output verified"
}
