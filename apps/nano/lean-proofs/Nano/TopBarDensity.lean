/-
  Nano/TopBarDensity.lean — the top bar's density rules.

  Executable Zig port: `apps/nano/src/top_bar_rules.zig` (`paneShed`,
  `rollUp`, `splitFits`) and `MotionToken` / `Tween` in
  `apps/nano/src/motion_rules.zig`. `UxVectors.lean` emits witness rows
  (`density_*`) that `tests_ux_proofs.zig` replays against the Zig.

  (1) Roll-up is monotone: a pane, a split tab and a "+N" chip are each at
      least as loud as every state they stand for, nested or not, and show
      one of them.
  (2) A pane header sheds inner tabs, then the project chip, then the
      computer chip; nothing is drawn below its normal size; the parts add
      up to the pane. The title's x never moves: the layout never reads
      focus or hover. Its y moves only when focus changes what the chip row
      under it shows (`titleDy`): centred on its mark over an empty row,
      on the first line above chips.
  (3) Hysteresis: what a pane drew last frame never keeps a control that
      no longer fits, and a wobble of a few points flips the header once.
  (4) Every top-bar tween (`move`, `fade`, `swap`: ease-out quint) is
      monotone, never overshoots, is past 90% at half its time (not
      linear), rests exactly at its target when its time is up, and asks for
      no frame after that.
-/

namespace Nano.TopBarDensity

/-! ### Constants (as `top_bar_rules.zig`) -/

def tabMinW : Nat := 112
def tabGap : Nat := 3
def moreW : Nat := 34
def leadW : Nat := 27
def trailPad : Nat := 4
def controlW : Nat := 18
def controlsReserve : Nat := 6 + controlW + 4 + controlW
def headerCore : Nat := leadW + controlsReserve + trailPad
def titleMin : Nat := 64
def chipMinW : Nat := 56
def chipGap : Nat := 6
def hysteresis : Nat := 6
def minPaneW : Nat := 200

/-! ### (1) Roll-up -/

def rollUp (xs : List Nat) : Nat := xs.foldr max 0

theorem rollUp_ge {x : Nat} : ∀ {xs : List Nat}, x ∈ xs → x ≤ rollUp xs
  | [], h => by cases h
  | y :: ys, h => by
    simp only [rollUp, List.foldr] at *
    rcases List.mem_cons.mp h with rfl | h'
    · exact Nat.le_max_left _ _
    · exact Nat.le_trans (rollUp_ge h') (Nat.le_max_right _ _)

theorem rollUp_mem : ∀ {xs : List Nat}, xs ≠ [] → rollUp xs ∈ xs
  | [], h => absurd rfl h
  | [y], _ => by simp [rollUp]
  | y :: z :: zs, _ => by
    have ih := @rollUp_mem (z :: zs) (by simp)
    show max y (rollUp (z :: zs)) ∈ y :: z :: zs
    rcases Nat.le_total y (rollUp (z :: zs)) with hle | hle
    · rw [Nat.max_eq_right hle]; exact List.mem_cons_of_mem _ ih
    · rw [Nat.max_eq_left hle]; exact List.mem_cons_self

/-- Pane → split tab → "+N" chip: the chip is at least as loud as any tab
    inside any pane inside any tab it hides. -/
theorem rollUp_nested {x : Nat} {xs : List Nat} {xss : List (List Nat)}
    (hx : x ∈ xs) (hxs : xs ∈ xss) : x ≤ rollUp (xss.map rollUp) :=
  Nat.le_trans (rollUp_ge hx) (rollUp_ge (List.mem_map_of_mem hxs))

/-! ### (2) Shedding -/

structure Shed where
  innerShown : Nat
  innerHidden : Nat
  project : Bool
  computer : Bool
  slotW : Nat
  titleX : Nat
  titleW : Nat
  reserve : Nat
deriving DecidableEq, Repr

def fits (room need : Nat) (was : Option Bool) : Bool :=
  room ≥ need + (if was.getD true then 0 else hysteresis)

def chipsNeed (p c : Bool) : Nat :=
  (if p then chipMinW else 0) + (if c then chipMinW else 0) + (if p && c then chipGap else 0)

def tabsFit (avail inactive : Nat) : Nat :=
  if inactive * (tabMinW + tabGap) ≤ avail then inactive
  else min (inactive - 1) ((avail - (moreW + tabGap)) / (tabMinW + tabGap))

def clampN (x lo hi : Nat) : Nat := min (max x lo) hi

def paneShed (w inactive : Nat) (hasProject hasComputer : Bool) (prev : Option Shed)
    (focused hovered : Bool) : Shed :=
  let _ := focused
  let _ := hovered
  let more := if inactive > 0 then moreW + tabGap else 0
  let room0 := w - (headerCore + more)
  let computer := hasComputer && fits room0 chipMinW (prev.map (·.computer))
  let project := hasProject && (!hasComputer || computer) &&
    fits room0 (chipsNeed true computer) (prev.map (·.project))
  let slotNeed := headerCore + max titleMin (chipsNeed project computer)
  let avail := w - slotNeed
  let now := tabsFit avail inactive
  let shown := match prev with
    | some p => clampN p.innerShown (tabsFit (avail - hysteresis) inactive) now
    | none => now
  let hidden := inactive - shown
  let used := shown * (tabMinW + tabGap) + (if hidden > 0 then moreW + tabGap else 0)
  let slotW := w - used
  { innerShown := shown, innerHidden := hidden, project := project, computer := computer,
    slotW := slotW, titleX := leadW, titleW := slotW - headerCore, reserve := controlsReserve }

/-- Focus and hover never reach the layout: the title cannot move. -/
theorem title_ignores_focus_and_hover (w n : Nat) (p c : Bool) (prev : Option Shed)
    (f h f' h' : Bool) : paneShed w n p c prev f h = paneShed w n p c prev f' h' := rfl

theorem title_x_fixed (w n : Nat) (p c : Bool) (prev : Option Shed) (f h : Bool) :
    (paneShed w n p c prev f h).titleX = leadW := rfl

theorem controls_keep_hit_size (w n : Nat) (p c : Bool) (prev : Option Shed) (f h : Bool) :
    (paneShed w n p c prev f h).reserve ≥ 2 * controlW := by
  simp [paneShed, controlsReserve, controlW]

/-- A title's offset below the header's first line: half a 14 pt line over
    an empty chip row, none above chips. Nothing else moves it. -/
def titleLine : Nat := 14

def titleDy (chipRowEmpty : Bool) : Nat := if chipRowEmpty then titleLine / 2 else 0

theorem title_y_only_by_chip_row (e : Bool) :
    titleDy e = if e then 7 else 0 := by
  cases e <;> rfl

/-- The title never leaves its line: centred, it is still inside the
    header's two lines (14 + 14). -/
theorem title_stays_in_header (e : Bool) : titleDy e + titleLine ≤ 2 * titleLine := by
  cases e <;> decide

/-- One cell: shed order, readable chips, and conservation. -/
def shedCell (w n : Nat) (p c : Bool) (prev : Option Shed) : Bool :=
  let s := paneShed w n p c prev false false
  let used := s.innerShown * (tabMinW + tabGap) + (if s.innerHidden > 0 then moreW + tabGap else 0)
  -- (a) order: the project chip goes only after every tab, the computer last.
  (!(p && !s.project) || s.innerShown == 0) &&
  (!(c && !s.computer) || !s.project) &&
  (s.innerShown + s.innerHidden == n) &&
  -- (b) a chip is readable or absent; a tab leaves the slot its title.
  (!(s.project || s.computer) || s.titleW ≥ chipsNeed s.project s.computer) &&
  (s.innerShown == 0 || s.titleW ≥ max titleMin (chipsNeed s.project s.computer)) &&
  -- (c) conservation once the pane holds its core.
  (w < headerCore + moreW + tabGap || (used + s.slotW == w && s.slotW == s.titleW + headerCore))

def widths : List Nat := (List.range 301).map (· * 3)

def shedCube : Bool :=
  widths.all fun w =>
    [0, 1, 2, 3, 4].all fun n =>
      [false, true].all fun p =>
        [false, true].all fun c => shedCell w n p c none

theorem shed_cube_holds : shedCube = true := by native_decide

/-! ### (3) Hysteresis -/

def sameHeader (a b : Shed) : Bool :=
  a.innerShown == b.innerShown && a.project == b.project && a.computer == b.computer

/-- Narrowing past every threshold, then wobbling a few points around it:
    one change, and the rule's guarantees hold at every step. -/
def wobbleCell (w n : Nat) (p c : Bool) : Bool :=
  let wide := paneShed w n p c none false false
  let narrow := paneShed (w - 1) n p c none false false
  if sameHeader wide narrow then true else
  let steps := [w, w - 1, w, w + 1, w - 1, w + 2, w, w - 1, w + hysteresis - 1, w - 1, w]
  let res := steps.foldl (fun (acc : Shed × Nat × Bool) x =>
      let s := paneShed x n p c (some acc.1) false false
      let fresh := paneShed x n p c none false false
      (s, acc.2.1 + (if sameHeader acc.1 s then 0 else 1),
        acc.2.2 && shedCell x n p c (some acc.1) && s.innerShown ≤ fresh.innerShown))
    (wide, 0, true)
  res.2.1 ≤ 1 && res.2.2

def wobbleCube : Bool :=
  ((List.range 500).map (· + 2)).all fun w =>
    [0, 1, 3].all fun n =>
      [false, true].all fun p =>
        [false, true].all fun c => wobbleCell w n p c

theorem wobble_cube_holds : wobbleCube = true := by native_decide

/-! ### Split room -/

/-- `extent` split into `n` panes `gap` apart leaves each `minPaneW`. -/
def splitFits (extent n gap : Nat) : Bool :=
  n ≤ 1 || extent ≥ gap * (n - 1) + minPaneW * n

theorem split_fits_monotone_in_extent (e e' n gap : Nat) (h : e ≤ e')
    (hf : splitFits e n gap = true) : splitFits e' n gap = true := by
  unfold splitFits at *
  simp only [Bool.or_eq_true, decide_eq_true_eq] at *
  omega

theorem eight_panes_fit_1920_with_sidebar : splitFits 1655 8 6 = true := by decide
theorem five_panes_refused_at_1200_with_sidebar : splitFits 935 5 6 = false := by decide

/-! ### (4) Tweens: ease-out quint, in thousandths -/

/-- Each token's time in milliseconds: `move` is the ⌘D reveal's 240. -/
def tokenMs : Nat → Nat
  | 0 => 240  -- move
  | 1 => 160  -- fade
  | _ => 250  -- swap

/-- The eased value (0..1000) `e` ms into a tween of `d` ms:
    1000 · (1 − (1 − e/d)^5), rounded down. -/
def tweenMilli (d e : Nat) : Nat :=
  if e ≥ d then 1000 else 1000 - (1000 * (d - e) ^ 5 + d ^ 5 - 1) / d ^ 5

/-- A tween asks for a frame only while its time is not up. -/
def requestsFrame (d e : Nat) : Bool := e < d

def tweenCell (tok : Nat) : Bool :=
  let d := tokenMs tok
  let es := List.range (d + 41)
  -- Monotone, bounded (no overshoot), exact and still at the end.
  es.all (fun e => tweenMilli d e ≤ tweenMilli d (e + 1) && tweenMilli d e ≤ 1000) &&
  tweenMilli d 0 == 0 &&
  es.all (fun e => !(e ≥ d) || (tweenMilli d e == 1000 && !requestsFrame d e)) &&
  es.all (fun e => !(e < d) || requestsFrame d e) &&
  -- Not linear: past 90% at half time (quint: 1 − 1/32).
  tweenMilli d (d / 2) ≥ 900

def tweenCube : Bool := [0, 1, 2].all tweenCell

theorem tween_cube_holds : tweenCube = true := by native_decide

end Nano.TopBarDensity
