/-!
Buffer contraction required by SPEC.md PD-10.

A state assigns every signal pin to a net. A net created by an inserted buffer
has a parent, the net that drives the buffer. Contracting the inserted buffers
follows parents to a net without one. For one mapped design, every sequence of
inserting buffers and removing inserted buffers contracts to the mapped design.
Buffers can be removed in any order.
-/

variable {Pin Net : Type} [DecidableEq Net]

/-- Physical connectivity with the buffers that the package inserted. -/
structure State (Pin Net : Type) where
  net : Pin → Net
  parent : Net → Option Net

/-- `Root s n g`: contracting inserted buffers joins net `n` to net `g`. -/
inductive Root (s : State Pin Net) : Net → Net → Prop
  | here {n} : s.parent n = none → Root s n n
  | up {n p g} : s.parent n = some p → Root s p g → Root s n g

/-- The mapped design before any insertion. -/
def initial (golden : Pin → Net) : State Pin Net := ⟨golden, fun _ => none⟩

/-- `m` is unused, both by pins and by buffers and by the mapped design. -/
def Fresh (golden : Pin → Net) (s : State Pin Net) (m : Net) : Prop :=
  (∀ q, s.net q ≠ m) ∧ s.parent m = none ∧ (∀ c, s.parent c ≠ some m) ∧ ∀ q, golden q ≠ m

/-- Inserts a buffer from `n` to the fresh net `m`, moving chosen loads. -/
def insertBuffer (s : State Pin Net) (n m : Net) (pins : Pin → Bool) (buffers : Net → Bool) :
    State Pin Net where
  net q := if s.net q = n ∧ pins q then m else s.net q
  parent c :=
    if c = m then some n
    else if s.parent c = some n ∧ buffers c then some m
    else s.parent c

/-- Removes the buffer that drives `m` from `n`; its loads return to `n`. -/
def removeBuffer (s : State Pin Net) (n m : Net) : State Pin Net where
  net q := if s.net q = m then n else s.net q
  parent c :=
    if c = m then none
    else if s.parent c = some m then some n
    else s.parent c

/-- Every connectivity that admitted edits can reach. -/
inductive Reachable (golden : Pin → Net) : State Pin Net → Prop
  | start : Reachable golden (initial golden)
  | insert {s n m} (pins : Pin → Bool) (buffers : Net → Bool) :
      Reachable golden s → n ≠ m → Fresh golden s m →
      Reachable golden (insertBuffer s n m pins buffers)
  | remove {s n m} :
      Reachable golden s → n ≠ m → s.parent m = some n → Reachable golden (removeBuffer s n m)

omit [DecidableEq Net] in
/-- Contraction gives one result. -/
theorem Root.unique {s : State Pin Net} {n g h : Net} (a : Root s n g) (b : Root s n h) :
    g = h := by
  induction a with
  | here e => cases b with
    | here _ => rfl
    | up f _ => rw [e] at f; cases f
  | up e _ ih => cases b with
    | here f => rw [e] at f; cases f
    | up f r => rw [e] at f; cases f; exact ih r

theorem root_insert {s : State Pin Net} {n m : Net} {pins : Pin → Bool} {buffers : Net → Bool}
    (hnm : n ≠ m) (noChild : ∀ c, s.parent c ≠ some m) :
    ∀ {c g}, Root s c g → c ≠ m → Root (insertBuffer s n m pins buffers) c g := by
  intro c g r
  induction r with
  | here e =>
    intro hc
    exact .here (by simp [insertBuffer, hc, e])
  | @up c p g e r ih =>
    intro hc
    have hp : p ≠ m := fun h => noChild c (h ▸ e)
    by_cases moved : p = n ∧ buffers c
    · obtain ⟨rfl, hb⟩ := moved
      exact .up (p := m) (by simp [insertBuffer, hc, e, hb]) (.up (by simp [insertBuffer]) (ih hp))
    · refine .up (p := p) ?_ (ih hp)
      have : ¬(s.parent c = some n ∧ buffers c) := by
        intro ⟨a, b⟩; rw [e] at a; exact moved ⟨Option.some.inj a, b⟩
      simp only [insertBuffer, hc, ite_false]; rw [ite_eq_right this, e]

theorem root_remove {s : State Pin Net} {n m : Net} (hnm : n ≠ m) (hm : s.parent m = some n) :
    ∀ {c g}, Root s c g → (c ≠ m → Root (removeBuffer s n m) c g) ∧ (c = m → Root (removeBuffer s n m) n g) := by
  intro c g r
  induction r with
  | here e =>
    refine ⟨fun hc => .here (by simp [removeBuffer, hc, e]), fun hc => ?_⟩
    rw [hc, hm] at e; cases e
  | @up c p g e r ih =>
    refine ⟨fun hc => ?_, fun hc => ?_⟩
    · by_cases hp : p = m
      · exact .up (p := n) (by simp [removeBuffer, hc, e, hp]) (ih.2 hp)
      · exact .up (p := p) (by simp [removeBuffer, hc, e, hp]) (ih.1 hp)
    · rw [hc, hm] at e; cases e; exact ih.1 hnm

/-- Contracting any reachable state gives the mapped net of every pin. -/
theorem contraction_is_exact {golden : Pin → Net} {s : State Pin Net}
    (h : Reachable golden s) : ∀ q, Root s (s.net q) (golden q) := by
  induction h with
  | start => intro q; exact .here rfl
  | @insert s n m pins buffers _ hnm fresh ih =>
    intro q
    have base := root_insert (pins := pins) (buffers := buffers) hnm fresh.2.2.1 (ih q) (fresh.1 q)
    by_cases moved : s.net q = n ∧ pins q
    · have : (insertBuffer s n m pins buffers).net q = m := by simp [insertBuffer, moved]
      rw [this]
      exact .up (p := n) (by simp [insertBuffer]) (moved.1 ▸ base)
    · have : (insertBuffer s n m pins buffers).net q = s.net q := by simp only [insertBuffer, moved, ite_false]
      rw [this]; exact base
  | @remove s n m _ hnm hm ih =>
    intro q
    have both := root_remove hnm hm (ih q)
    by_cases on : s.net q = m
    · have : (removeBuffer s n m).net q = n := by simp [removeBuffer, on]
      rw [this]; exact both.2 on
    · have : (removeBuffer s n m).net q = s.net q := by simp [removeBuffer, on]
      rw [this]; exact both.1 on

#print axioms contraction_is_exact
