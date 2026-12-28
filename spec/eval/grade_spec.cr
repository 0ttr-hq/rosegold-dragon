require "../spec_helper"

private def make_event(event : String, data : String) : JSON::Any
  JSON.parse(%({"ts":"2026-12-26T00:00:00.000Z","event":"#{event}","data":#{data}}))
end

private def passing_m2_trace : Array(JSON::Any)
  [
    make_event("spawn", %({"dimension":"minecraft:overworld","health":20,"food":20})),
    make_event("snapshot", %({"turn":1,"tick":100,"estimated_tokens":450,"phase":"m2.s0_base_kit","snapshot":{"dimension":"minecraft:overworld","health":20,"inventory":{},"goal":"M2 S0. Recommended next step: gather_blocks {}"}})),
    make_event("llm_response", %({"turn":1,"latency_ms":1000,"prompt_tokens":800,"completion_tokens":30,"tool":"gather_blocks"})),
    make_event("tool_result", %({"turn":1,"tool":"gather_blocks","ok":true})),
    make_event("snapshot", %({"turn":2,"tick":500,"estimated_tokens":600,"phase":"m2.s4_enter","snapshot":{"dimension":"minecraft:overworld","health":20,"inventory":{},"goal":"M2 S4. Recommended next step: enter_portal {}"}})),
    make_event("llm_response", %({"turn":2,"latency_ms":1200,"prompt_tokens":900,"completion_tokens":20,"tool":"enter_portal"})),
    make_event("snapshot", %({"turn":3,"tick":1200,"estimated_tokens":750,"phase":"m2.s6_rods","snapshot":{"dimension":"minecraft:the_nether","health":16,"inventory":{"blaze_rod":6},"goal":"M2 S6. Recommended next step: fight_blazes {}"}})),
    make_event("run_end", %({"reason":"m2_complete","m2_status":{"stage":"S7","blaze_rod":6,"dimension":"the_nether","alive":true,"deaths":0}})),
  ]
end

describe RosegoldDragon::Eval::Grade do
  it "passes a valid M2 trace with 6 blaze rods in the Nether and reports stage ticks" do
    score = RosegoldDragon::Eval::Grade.grade_m2(passing_m2_trace)
    score["passed"].as_bool.should be_true
    score["milestone"].as_s.should eq("M2")

    metrics = score["metrics"].as_h
    metrics["highest_stage"].as_s.should eq("S7")
    metrics["max_blaze_rods"].as_i64.should eq(6_i64)
    metrics["max_snapshot_tokens"].as_i64.should eq(750_i64)
    metrics["ladder_followed"].as_i64.should eq(2_i64)
    metrics["ladder_total"].as_i64.should eq(2_i64)

    ticks = metrics["stage_first_ticks"].as_h
    ticks["S0"].as_i64.should eq(100_i64)
    ticks["S4"].as_i64.should eq(500_i64)
    ticks["S6"].as_i64.should eq(1200_i64)
  end

  it "fails when any snapshot exceeds 2000 estimated tokens" do
    events = passing_m2_trace
    events[4] = make_event("snapshot", %({"turn":2,"tick":500,"estimated_tokens":2001,"phase":"m2.s4_enter","snapshot":{"dimension":"minecraft:overworld","health":20,"inventory":{}}}))
    score = RosegoldDragon::Eval::Grade.grade_m2(events)
    score["passed"].as_bool.should be_false
    score["checks"].as_h["all_snapshots_within_budget"].as_bool.should be_false
  end

  it "fails when dead at run_end" do
    events = passing_m2_trace
    events[-1] = make_event("run_end", %({"reason":"max_turns_reached","m2_status":{"stage":"S6","blaze_rod":6,"dimension":"the_nether","alive":false,"deaths":1}}))
    score = RosegoldDragon::Eval::Grade.grade_m2(events)
    score["passed"].as_bool.should be_false
    score["checks"].as_h["alive_at_end"].as_bool.should be_false
    score["metrics"].as_h["deaths"].as_i64.should eq(1_i64)
  end

  it "fails when fewer than 6 blaze rods were held or never entered the Nether" do
    few_rods = [
      make_event("spawn", %({"dimension":"minecraft:overworld","health":20,"food":20})),
      make_event("snapshot", %({"turn":1,"tick":100,"estimated_tokens":500,"phase":"m2.s6_rods","snapshot":{"dimension":"minecraft:the_nether","health":18,"inventory":{"blaze_rod":5}}})),
      make_event("run_end", %({"reason":"max_turns_reached","m2_status":{"stage":"S6","blaze_rod":5,"dimension":"the_nether","alive":true,"deaths":0}})),
    ]
    RosegoldDragon::Eval::Grade.grade_m2(few_rods)["passed"].as_bool.should be_false

    overworld_only = [
      make_event("spawn", %({"dimension":"minecraft:overworld","health":20,"food":20})),
      make_event("snapshot", %({"turn":1,"tick":100,"estimated_tokens":500,"phase":"m2.s3_portal","snapshot":{"dimension":"minecraft:overworld","health":18,"inventory":{"blaze_rod":6}}})),
      make_event("run_end", %({"reason":"max_turns_reached","m2_status":{"stage":"S3","blaze_rod":6,"dimension":"overworld","alive":true,"deaths":0}})),
    ]
    RosegoldDragon::Eval::Grade.grade_m2(overworld_only)["passed"].as_bool.should be_false
  end

  it "fails when spawn event is missing" do
    events = passing_m2_trace[1..]
    score = RosegoldDragon::Eval::Grade.grade_m2(events)
    score["passed"].as_bool.should be_false
    score["checks"].as_h["connected"].as_bool.should be_false
  end
end
