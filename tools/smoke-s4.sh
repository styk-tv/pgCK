#!/usr/bin/env bash
# smoke-s4.sh — the governed SQL suite, in its own throwaway copy of the stack.
#
# Starts compose/compose.yml as project pgck-s4 with an empty volume, runs every
# test below IN ORDER (they share one database and build on each other), and stops
# at the first failure. Container and volume are removed at the end. pgck-dev and
# the benches are never touched.
#
# Run: just smoke-s4
set -euo pipefail
cd "$(dirname "$0")/.."

export PGCK_TEST_CONTAINER="${PGCK_TEST_CONTAINER:-pgck-s4}"
stack() { docker compose -f compose/compose.yml -p "$PGCK_TEST_CONTAINER" "$@"; }

SUITE=(
  s4_validate.sql
  s4_seal_ok.sql
  s4_seal_reject.sql
  s4_verify.sql
  s9_seal_participant.sql
  s11_ci_a4_role_floor.sql
  s12_ci_a3_ring1_definer.sql
  s13_ci_a2_dispatch_only.sql
  s14_ci_a1_sidecar.sh
  s15_alpha_web2_verbs.sql
  s16_ci_b5_plane_epoch.sql
  s17_ci_b4_registry.sql
  s18_ci_b3_validate_report.sql
  s19_ci_b2_plane_route.sql
  s20_ci_b1_routing_authority.sql
  s21_ci_c4_plans_table.sql
  s22_ci_c3_plan_compiler.sql
  s23_ci_c2_epoch_invalidation.sql
  s24_ci_d6_governance_ontology.sql
  s25_ci_d5_propose_change.sql
  s26_ci_d4_vote_quorum.sql
  s27_ci_d3_apply_cascade.sql
  s28_ci_d2_fenced_rawttl.sql
  s29_ci_e5_typed_query.sql
  s30_ci_e4_reach.sql
  s31_ci_e3_transition_snapshot.sql
  s32_ci_e2_concept_match.sql
  s33_ci_e1_hot_loop.sql
  s35_instance_retire.sql
  s36_instance_update_patch.sql
  s37_tier1_consumer_fixes.sql
  s38_generic_typed_create.sql
  s39_graph_apply_type_evolution.sql
  s40_reach_edge_materialization.sql
  s41_governed_query_affordance.sql
  s42_query_shape.sql
  s43_declared_predicates.sql
  s44_transition_map.sql
  s45_update_patch.sql
  s46_validation_report.sql
  s47_governed_concept_match.sql
  s48_domain_kernel_shape.sql
  s49_adopt_kernel_ttl.sql
  s50_bare_id_roundtrip.sql
  s51_provenance_id_form.sql
  s52_epsilon_materialize.sql
  s53_dispersion.sql
  s54_query_key_resolution.sql
  s55_governed_derived_read.sql
  s56_transition_project_robust.sql
  s57_create_typed_core_lifecycle.sql
  s58_identity_persistence.sql
  s60_msg_by.sql
  s61_undeclared_type_refused.sql
  s62_epoch_materialization.sql
  s63_kernel_resolution.sql
  s64_proof_obligation.sql
  s65_structural_grounding.sql
  s66_identity_evidence.sql
  s67_closed_shape_and_118.sql
  s68_severity_and_census.sql
  s69_authority_join.sql
  s70_kernel_planes_agree.sql
  s71_identity_key_is_minted.sql
  s72_state_is_not_health.sql
  s74_germinate_stamps_segment.sql
  s75_required_properties_have_emitters.sql
  s76_germinate_ownership_guard.sql
  s77_epsilon_zero_is_a_state.sql
  s78_outstanding_list.sql
  s79_engine_surface_adopted.sql
  s80_scratch_reaper.sql
  s81_kernel_policy_projector.sql
  s82_ownership_patch_guard.sql
  s83_identity_and_attribution.sql
  s84_epoch_rename_honest_stamp.sql
  s85_affordance_both_halves.sql
  s86_typed_refusals.sql
  s87_agents_and_roles.sql
  s88_scope_and_orbit.sql
  s89_signal_score_orbit.sql
  s90_adoption_orphaned.sql
  s91_adoption_prevalidation.sql
  s92_tick_seals_under_its_own_law.sql
  s93_germinate_label_is_a_turtle_literal.sql
  s94_delegate_affordance_routes_and_carries.sql
  s95_undeclared_key_is_reported.sql
  s96_upgrade_floor_covers_functions.sql
  s97_arrival_and_agreement.sql
  s98_workspace_memory.sql
  s99_shared_decisions.sql
  s100_the_owner_decides.sql
  s101_whose_record_it_is.sql
  s102_only_the_named_person.sql
  s103_whose_way_it_is.sql
  s104_waves.sql
  s105_reads_go_first.sql
  s106_the_joined_graph.sql
  s107_a_full_door.sql
  s108_one_check_for_the_proofs.sql
  s109_what_is_judged_is_what_is_kept.sql
  s110_what_comes_from_outside_stays_text.sql
  s111_what_a_client_can_build_on.sql
  s112_a_module_that_was_updated.sql
  s113_a_module_by_agreement.sql
  s114_what_a_change_does.sql
  s115_where_a_claim_applies.sql
  s116_what_speaks_against_a_claim.sql
  s117_what_a_chat_did.sql
  s118_decisions_outlive_the_door.sql
  s119_a_wave_has_a_design_file.sql
  s120_a_file_gives_no_more.sql
  s121_a_foreign_graph_says_nothing.sql
  s122_a_wave_notes_its_code_graphs.sql
  s123_code_graphs_beside_the_door.sql
  s124_a_long_chain_is_whole.sql
  s115_only_the_rules_about_it.sql
)

fail() { echo "s4 FAIL: $*" >&2; exit 1; }
trap 'stack down -v >/dev/null 2>&1' EXIT
stack down -v >/dev/null 2>&1
if ! stack up -d --wait pgck; then
  docker logs --tail 30 "$PGCK_TEST_CONTAINER"
  fail "the stack did not start"
fi

SQL() { docker exec -i "$PGCK_TEST_CONTAINER" psql -U pgck -d pgck -v ON_ERROR_STOP=1 "$@"; }
SQL -tAc "SELECT 'pgck ' || ckp.version() || ' · ' || ckp.build_id()"

for t in "${SUITE[@]}"; do
  echo "── $t"
  case "$t" in
    *.sh) bash "src/sql/test/$t" || fail "$t" ;;
    *)    SQL < "src/sql/test/$t" || fail "$t" ;;
  esac
done
echo "smoke_s4: PASS (${#SUITE[@]} tests)"
