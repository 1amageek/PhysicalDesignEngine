---------------------------- MODULE Publication ----------------------------
(* Publication protocol required by SPEC.md PD-41 and PD-42.                *)
(* Several attempts execute one request under one run identity. An attempt  *)
(* can be cancelled, refused, terminated or hit by a storage fault at every *)
(* step. The run has one outcome slot. Creating it exclusively is the only  *)
(* commit point.                                                            *)
EXTENDS Naturals, FiniteSets

CONSTANTS Attempts,    \* attempts of the same request
          Requests,    \* requests that claim the same run identity
          MaxFaults    \* bound on storage faults and terminations

ASSUME MaxFaults \in Nat

Empty == [kind |-> "empty", request |-> "none"]
Outcome(k, r) == [kind |-> k, request |-> r]

VARIABLES
  request,   \* request executed by each attempt
  pc,        \* step of each attempt
  want,      \* outcome that the attempt tries to record
  staged,    \* requests whose revision bytes are visible in the object area
  durable,   \* requests whose revision bytes survive termination of the host
  slot,      \* the outcome slot of the run
  slotSafe,  \* the slot survives termination of the host
  reply,     \* status returned to the caller of each attempt
  faults

vars == <<request, pc, want, staged, durable, slot, slotSafe, reply, faults>>

Init ==
  /\ request \in [Attempts -> Requests]
  /\ pc = [a \in Attempts |-> "build"]
  /\ want = [a \in Attempts |-> "none"]
  /\ staged = {} /\ durable = {}
  /\ slot = Empty /\ slotSafe = FALSE
  /\ reply = [a \in Attempts |-> "none"]
  /\ faults = 0

Goto(a, s) == pc' = [pc EXCEPT ![a] = s]
Fault == faults < MaxFaults /\ faults' = faults + 1

\* Construction and checks end with a candidate or with a refusal.
Build(a) ==
  /\ pc[a] = "build"
  /\ \/ Goto(a, "stage") /\ UNCHANGED want
     \/ Goto(a, "record") /\ want' = [want EXCEPT ![a] = "blocked"]
  /\ UNCHANGED <<request, staged, durable, slot, slotSafe, reply, faults>>

\* Cancellation is observed at any point before the attempt to commit.
Cancel(a) ==
  /\ pc[a] \in {"build", "stage", "sync", "verify"}
  /\ Goto(a, "record") /\ want' = [want EXCEPT ![a] = "cancelled"]
  /\ UNCHANGED <<request, staged, durable, slot, slotSafe, reply, faults>>

Stage(a) ==
  /\ pc[a] = "stage" /\ Goto(a, "sync")
  /\ staged' = staged \union {request[a]}
  /\ UNCHANGED <<request, want, durable, slot, slotSafe, reply, faults>>

Sync(a) ==
  /\ pc[a] = "sync" /\ request[a] \in staged /\ Goto(a, "verify")
  /\ durable' = durable \union {request[a]}
  /\ UNCHANGED <<request, want, staged, slot, slotSafe, reply, faults>>

\* The stored bytes are read back and checked before the commit.
Verify(a) ==
  /\ pc[a] = "verify"
  /\ IF request[a] \in staged
       THEN Goto(a, "record") /\ want' = [want EXCEPT ![a] = "completed"]
       ELSE Goto(a, "stage") /\ UNCHANGED want
  /\ UNCHANGED <<request, staged, durable, slot, slotSafe, reply, faults>>

\* The commit point. Exclusive creation keeps the first outcome.
Record(a) ==
  /\ pc[a] = "record" /\ Goto(a, "secure")
  /\ slot' = IF slot = Empty THEN Outcome(want[a], request[a]) ELSE slot
  /\ slotSafe' = IF slot = Empty THEN FALSE ELSE slotSafe
  /\ UNCHANGED <<request, want, staged, durable, reply, faults>>

Secure(a) ==
  /\ pc[a] = "secure" /\ slot # Empty /\ Goto(a, "answer")
  /\ slotSafe' = TRUE
  /\ UNCHANGED <<request, want, staged, durable, slot, reply, faults>>

\* The reply always comes from the slot, never from the attempt's own intent.
Answer(a) ==
  /\ pc[a] = "answer" /\ Goto(a, "done")
  /\ reply' = [reply EXCEPT ![a] =
       IF slot.request = request[a] THEN slot.kind ELSE "identityConflict"]
  /\ UNCHANGED <<request, want, staged, durable, slot, slotSafe, faults>>

\* Storage reports an error. The commit can have taken effect or not.
StorageError(a) ==
  /\ pc[a] \in {"stage", "sync", "verify", "record", "secure"}
  /\ Fault /\ Goto(a, "done")
  /\ \/ pc[a] = "record" /\ slot = Empty
        /\ slot' = Outcome(want[a], request[a]) /\ slotSafe' = FALSE
     \/ UNCHANGED <<slot, slotSafe>>
  /\ reply' = [reply EXCEPT ![a] = "failedUnknown"]
  /\ UNCHANGED <<request, want, staged, durable>>

\* The host stops. Bytes that were not synchronized can be lost.
HostStop ==
  /\ Fault
  /\ staged' = durable
  /\ slot' \in (IF slotSafe THEN {slot} ELSE {slot, Empty})
  /\ slotSafe' = (slot' # Empty)
  /\ pc' = [a \in Attempts |-> IF pc[a] = "done" THEN "done" ELSE "stopped"]
  /\ UNCHANGED <<request, want, durable, reply>>

\* The caller repeats the same request after termination or an unknown result.
Repeat(a) ==
  /\ \/ pc[a] = "stopped"
     \/ pc[a] = "done" /\ reply[a] = "failedUnknown"
  /\ Goto(a, IF slot = Empty THEN "build" ELSE "secure")
  /\ want' = [want EXCEPT ![a] = "none"]
  /\ reply' = [reply EXCEPT ![a] = "none"]
  /\ UNCHANGED <<request, staged, durable, slot, slotSafe, faults>>

Step(a) == Build(a) \/ Stage(a) \/ Sync(a) \/ Verify(a) \/ Record(a)
           \/ Secure(a) \/ Answer(a) \/ Repeat(a)

Next == HostStop \/ \E a \in Attempts : Step(a) \/ Cancel(a) \/ StorageError(a)

Spec == Init /\ [][Next]_vars /\ \A a \in Attempts : WF_vars(Step(a))

----------------------------------------------------------------------------
\* No revision is discoverable unless its bytes are present and durable.
NoPartialRevision == slot.kind = "completed" =>
  slot.request \in staged /\ slot.request \in durable

\* A definite reply agrees with the recorded outcome of the run.
RepliesAgree == \A a \in Attempts :
  reply[a] \in {"completed", "blocked", "cancelled"} =>
    slot = Outcome(reply[a], request[a])

\* Hence a cancelled or blocked run never has a revision.
NoRevisionAfterRefusal == \A a \in Attempts :
  reply[a] \in {"blocked", "cancelled"} => slot.kind # "completed"

\* A definite outcome is durable before a caller sees it.
RepliesDurable == \A a \in Attempts :
  reply[a] \in {"completed", "blocked", "cancelled", "identityConflict"} => slotSafe

\* An outcome that is durable is never replaced: at most one revision.
OutcomeIsFinal == [][slotSafe => slot' = slot]_vars

\* Every attempt that is repeated ends with a definite reply.
Resolvable == \A a \in Attempts : <>[](reply[a] \notin {"none", "failedUnknown"})
=============================================================================
