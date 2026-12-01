/-
  Loader ring motion (`SpinnerMotion`).

  The loader ring turns by a per-frame advance computed from the time since
  the frame that last drew it. Two regimes:

  * `continuous`: frames are arriving faster than the ring would turn one
    step (streaming text, an animation, scrolling, the pointer): the ring
    follows time at one turn a second, as smooth as the frames that exist.
  * `stepped`: the ring is the only thing asking for frames, so they come at
    the loader cadence (`loaderIntervalMs`, #814: 500 ms focused, 1500 ms in
    a background window). Each such frame advances one fixed step.

  The regime is read off the frame interval itself (`regimeOf`), so a switch
  between them needs no state and cannot jump. Reduced motion holds the ring
  still, and the ring asks for no frame off screen or under reduced motion.

  Units are integers so Lean and Zig agree bit for bit: time in
  milliseconds, angle in millidegrees (`turn` = 360 000).

  Executable Zig port: `SpinnerMotion` in `apps/nano/src/ux_rules.zig`, run
  by `SpinnerClock` in `apps/nano/src/view_agent_work.zig`. Witness rows:
  `spin_*` in `UxVectors.lean` / `apps/nano/src/ux_proof_vectors.csv`.
-/

namespace Nano.SpinnerMotion

/-- One turn, in millidegrees. -/
def turn : Nat := 360000
/-- Half a turn: an advance this large or larger reads as no direction. -/
def halfTurn : Nat := 180000
/-- One turn a second: millidegrees per millisecond. -/
def speed : Nat := 360
/-- The most one frame may turn the ring: 60°. -/
def maxStep : Nat := 60000

inductive Regime where
  | continuous
  | stepped
deriving DecidableEq, Repr, BEq

/-- Frames closer together than one step's worth of turning are being drawn
for something else; further apart, the ring is stepping on its own. -/
def regimeOf (dtMs : Nat) : Regime :=
  if speed * dtMs < maxStep then .continuous else .stepped

/-- How far one frame turns the ring, `dtMs` after the frame that last drew it. -/
def advance (r : Regime) (dtMs : Nat) (reduced : Bool) : Nat :=
  if reduced || dtMs == 0 then 0
  else match r with
    | .continuous => min (speed * dtMs) maxStep
    | .stepped => maxStep

/-- The advance the ring actually takes: in the regime its interval puts it in. -/
def step (dtMs : Nat) (reduced : Bool) : Nat :=
  advance (regimeOf dtMs) dtMs reduced

/-- The next drawn angle from the last drawn one. -/
def nextPhase (phase dtMs : Nat) (reduced : Bool) : Nat :=
  (phase + step dtMs reduced) % turn

/-- `view_kit.loaderInterval` (#814): at most 2 Hz focused, a third of that behind. -/
def loaderIntervalMs (requestedMs : Nat) (windowActive : Bool) : Nat :=
  let i := max requestedMs 500
  if windowActive then i else i * 3

/-- `view_kit.loaderFrame` gates: a ring off screen or under reduced motion
schedules no frame of its own. -/
def requestsFrame (onScreen reduced : Bool) : Bool :=
  onScreen && !reduced

/-! ### (1) Every frame turns the ring forward, by less than half a turn. -/

theorem advance_pos_lt_half (r : Regime) (dtMs : Nat) (h : 0 < dtMs) :
    0 < advance r dtMs false ∧ advance r dtMs false < halfTurn := by
  have hne : (dtMs == 0) = false := by simp; omega
  cases r <;> simp [advance, hne, speed, maxStep, halfTurn] <;> omega

theorem step_pos_lt_half (dtMs : Nat) (h : 0 < dtMs) :
    0 < step dtMs false ∧ step dtMs false < halfTurn :=
  advance_pos_lt_half _ _ h

/-- The advance in closed form: one turn a second, capped at one step. -/
theorem step_eq_min (dtMs : Nat) : step dtMs false = min (speed * dtMs) maxStep := by
  unfold step regimeOf advance
  by_cases h0 : dtMs = 0
  · subst h0; simp
  · have hne : (dtMs == 0) = false := by simp; omega
    by_cases h : speed * dtMs < maxStep
    · simp [h, hne]
    · simp [h, hne]; simp [speed, maxStep] at h ⊢; omega

theorem long_interval_steps (dtMs : Nat) (h : maxStep ≤ speed * dtMs) :
    regimeOf dtMs = .stepped ∧ step dtMs false = maxStep := by
  refine ⟨?_, ?_⟩
  · have : ¬ speed * dtMs < maxStep := by omega
    simp [regimeOf, this]
  · rw [step_eq_min]; omega

/-- Every interval the cadence policy produces, the 1.5 s background one
included, is a stepped frame of exactly one 60° step: a fixed step is
enough at every cadence, so no window needs a still ring. -/
theorem cadence_frames_step_once (requestedMs : Nat) (windowActive : Bool) :
    regimeOf (loaderIntervalMs requestedMs windowActive) = .stepped ∧
    step (loaderIntervalMs requestedMs windowActive) false = maxStep := by
  apply long_interval_steps
  cases windowActive <;> simp [loaderIntervalMs, speed, maxStep] <;> omega

/-! ### (2) No frame turns the ring more than `maxStep`. -/

theorem advance_le_maxStep (r : Regime) (dtMs : Nat) (reduced : Bool) :
    advance r dtMs reduced ≤ maxStep := by
  unfold advance
  split
  · exact Nat.zero_le _
  · cases r <;> simp [maxStep] <;> omega

theorem maxStep_lt_quarter : maxStep < turn / 4 := by decide

/-! ### (3) Switching regimes is seamless and monotone. -/

/-- At the boundary both regimes give the same advance: switching from one to
the other never jumps. -/
theorem regimes_agree_once_a_step_has_passed (dtMs : Nat) (h : maxStep ≤ speed * dtMs) :
    advance .continuous dtMs false = advance .stepped dtMs false := by
  have hpos : 0 < dtMs := by
    rcases Nat.eq_zero_or_pos dtMs with h0 | h0
    · subst h0; simp [maxStep, speed] at h
    · exact h0
  have hne : (dtMs == 0) = false := by simp; omega
  simp [advance, hne]; omega

/-- A longer wait never turns the ring less: the advance is monotone in the
frame interval across both regimes. -/
theorem step_monotone (a b : Nat) (hab : a ≤ b) :
    step a false ≤ step b false := by
  rw [step_eq_min, step_eq_min]
  have : speed * a ≤ speed * b := Nat.mul_le_mul_left _ hab
  omega

/-- Never backwards: the forward distance from the last drawn angle to the
next one is exactly the advance (which is below half a turn). -/
theorem next_phase_moves_forward (phase dtMs : Nat) (reduced : Bool) (hp : phase < turn) :
    (nextPhase phase dtMs reduced + turn - phase) % turn = step dtMs reduced := by
  have hs : step dtMs reduced ≤ maxStep := advance_le_maxStep _ _ _
  unfold nextPhase
  simp only [turn, maxStep] at *
  omega

/-! ### (4) Reduced motion holds the ring still. -/

theorem reduced_motion_is_still (r : Regime) (dtMs : Nat) :
    advance r dtMs true = 0 := by
  simp [advance]

theorem reduced_motion_keeps_phase (phase dtMs : Nat) (hp : phase < turn) :
    nextPhase phase dtMs true = phase := by
  simp [nextPhase, step, advance, Nat.mod_eq_of_lt hp]

/-! ### (5) No frame of its own off screen or under reduced motion. -/

theorem no_frame_off_screen_or_reduced (onScreen reduced : Bool) :
    requestsFrame false reduced = false ∧ requestsFrame onScreen true = false := by
  cases onScreen <;> cases reduced <;> decide

def spinnerCube : Bool :=
  step 16 false == 5760 &&
  step 166 false == 59760 &&
  step 167 false == 60000 &&
  step 500 false == 60000 &&
  step 1500 false == 60000 &&
  step 0 false == 0 &&
  step 500 true == 0 &&
  loaderIntervalMs 33 true == 500 &&
  loaderIntervalMs 33 false == 1500 &&
  requestsFrame true false == true

theorem spinner_cube_holds : spinnerCube = true := by decide

end Nano.SpinnerMotion
