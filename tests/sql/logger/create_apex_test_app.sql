-- Create the disposable application for test_apex_isolation.sql and
-- test_apex_secrets.sql. Run as the Logger owner mapped to the workspace.
-- Arguments: workspace, application ID, APEX release.
-- @tests/sql/logger/create_apex_test_app.sql MY_WORKSPACE 104 26.1.5
-- It uses the import API that APEX exports call. Other releases may differ.
-- Component IDs are unique per instance, so they include the application ID.
set verify off
declare
  procedure item(p_no number, p_name varchar2, p_kind varchar2 default 'TEXT_FIELD',
                 p_protection varchar2 default 'N', p_encrypt varchar2 default 'N') is
  begin
    wwv_flow_imp_page.create_page_item(p_id => &2 * 1000 + 20 + p_no, p_name => 'P1_' || p_name,
      p_item_sequence => p_no * 10, p_item_plug_id => &2 * 1000 + 20, p_prompt => p_name,
      p_display_as => 'NATIVE_' || p_kind, p_protection_level => p_protection,
      p_encrypt_session_state_yn => p_encrypt);
  end;
begin
  apex_util.set_workspace('&1');
  wwv_flow_imp.import_begin(p_version_yyyy_mm_dd => '2026.03.30', p_release => '&3',
    p_default_workspace_id => apex_util.find_security_group_id('&1'),
    p_default_application_id => &2, p_default_id_offset => 0, p_default_owner => user);
  wwv_flow_imp.create_flow(p_id => &2, p_owner => user, p_name => 'Logger Snapshot Test',
    p_alias => 'LOGGER&2', p_flow_language => 'en', p_flow_language_derived_from => 'SESSION');
  wwv_flow_imp_shared.create_flow_item(p_id => &2 * 1000 + 1, p_name => 'LOGGER_PROBE', p_protection_level => 'N');
  wwv_flow_imp_shared.create_flow_item(p_id => &2 * 1000 + 2, p_name => 'LOGGER_PRIVATE', p_protection_level => 'N');
  wwv_flow_imp_shared.create_flow_item(p_id => &2 * 1000 + 3, p_name => 'LOGGER_RESTRICTED', p_protection_level => 'I');
  -- A session cannot start without a user interface and a theme.
  wwv_flow_imp_shared.create_user_interface(p_theme_id => 42, p_home_url => 'f?p=' || chr(38) || 'APP_ID.:1:' || chr(38) || 'SESSION.');
  wwv_flow_imp_shared.create_theme(p_id => &2 * 1000 + 10, p_theme_id => 42,
    p_theme_name => 'Logger Test', p_theme_internal_name => 'LOGGER_TEST');
  wwv_flow_imp_page.create_page(p_id => 1, p_name => 'Test', p_alias => 'TEST', p_step_title => 'Test');
  wwv_flow_imp_page.create_page_plug(p_id => &2 * 1000 + 20, p_plug_name => 'Test',
    p_plug_display_sequence => 10, p_plug_source_type => 'NATIVE_STATIC');
  item(1, 'KEY');
  item(2, 'PRIVATE');
  item(3, 'REST', 'TEXT_FIELD', 'I');
  item(4, 'ENC', 'TEXT_FIELD', 'N', 'Y');
  item(5, 'PASSWORD', 'PASSWORD');
  item(6, 'HIDDEN', 'HIDDEN');
  item(7, 'FILE', 'FILE');
  item(8, 'CHOICE_LOV', 'POPUP_LOV');
  item(9, 'CHOICE_CHECK', 'SINGLE_CHECKBOX');
  item(10, 'CHOICE_SHUTTLE', 'SHUTTLE');
  item(11, 'CHOICE_ONE', 'SELECT_ONE');
  item(12, 'CHOICE_MANY', 'SELECT_MANY');
  item(13, 'CHOICE_COMBO', 'COMBOBOX');
  wwv_flow_imp.import_end;
  commit;
end;
/
