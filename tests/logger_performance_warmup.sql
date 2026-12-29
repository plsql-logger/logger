-- Copyright (C) 2026 Roland Detterbeck
-- Run every warm-up workload in one SQL client session. The included workload
-- script deliberately owns neither error policy nor the client lifecycle.

-- Preserve the outer arguments under named variables: every nested @ call
-- replaces SQL*Plus' positional &1..&5 variables for the following call.
define warmup_run_id = '&1-warmup'
define warmup_iterations = '&2'

@"&script_dir/logger_performance_workload.sql" &warmup_run_id 00 &warmup_iterations debug_plain 1
@"&script_dir/logger_performance_workload.sql" &warmup_run_id 00 &warmup_iterations info_params 1
@"&script_dir/logger_performance_workload.sql" &warmup_run_id 00 &warmup_iterations error_stack 1
@"&script_dir/logger_performance_workload.sql" &warmup_run_id 00 &warmup_iterations timer_no_table 1
@"&script_dir/logger_performance_workload.sql" &warmup_run_id 00 &warmup_iterations mixed_write 1
@"&script_dir/logger_performance_workload.sql" &warmup_run_id 00 &warmup_iterations scope_filtered 1
-- The runner warms up suppressed separately after setting LEVEL to ERROR.
