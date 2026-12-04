---------------------------- MODULE ContainerHelper ----------------------------
EXTENDS Naturals, TLC

CONSTANTS Tasks, Generations

States == {"none", "reserved", "active", "cleanup_pending", "cleaning"}
NoTask == "no-task"

VARIABLES slot, gen, handle, cleaner

vars == <<slot, gen, handle, cleaner>>

TypeOK ==
  /\ slot \in [Tasks -> States]
  /\ gen \in 0..Generations
  /\ handle \in [Tasks -> 0..Generations]
  /\ cleaner \in Tasks \cup {NoTask}

Init ==
  /\ slot = [t \in Tasks |-> "none"]
  /\ gen = 0
  /\ handle = [t \in Tasks |-> 0]
  /\ cleaner = NoTask

Reserve(t) ==
  /\ slot[t] = "none"
  /\ gen < Generations
  /\ slot' = [slot EXCEPT ![t] = "reserved"]
  /\ handle' = handle
  /\ gen' = gen + 1
  /\ cleaner' = cleaner

Spawn(t) ==
  /\ slot[t] = "reserved"
  /\ slot' = [slot EXCEPT ![t] = "active"]
  /\ handle' = [handle EXCEPT ![t] = gen]
  /\ UNCHANGED <<gen, cleaner>>

StartFail(t) ==
  /\ slot[t] = "reserved"
  /\ slot' = [slot EXCEPT ![t] = "none"]
  /\ UNCHANGED <<gen, handle, cleaner>>

CancelStart(t) == StartFail(t)

Stop(t) ==
  /\ slot[t] = "active"
  /\ UNCHANGED vars

CleanupFail(t) ==
  /\ slot[t] = "active"
  /\ slot' = [slot EXCEPT ![t] = "cleanup_pending"]
  /\ UNCHANGED <<gen, handle, cleaner>>

Claim(t) ==
  /\ slot[t] = "cleanup_pending"
  /\ cleaner = NoTask
  /\ slot' = [slot EXCEPT ![t] = "cleaning"]
  /\ cleaner' = t
  /\ UNCHANGED <<gen, handle>>

Release(t) ==
  /\ slot[t] = "cleaning"
  /\ cleaner = t
  /\ slot' = [slot EXCEPT ![t] = "cleanup_pending"]
  /\ cleaner' = NoTask
  /\ UNCHANGED <<gen, handle>>

Reap(t) ==
  /\ slot[t] = "cleaning"
  /\ cleaner = t
  /\ slot' = [slot EXCEPT ![t] = "none"]
  /\ handle' = [handle EXCEPT ![t] = 0]
  /\ cleaner' = NoTask
  /\ UNCHANGED gen

Destroy(t) ==
  /\ slot[t] = "active"
  /\ slot' = [slot EXCEPT ![t] = "none"]
  /\ handle' = [handle EXCEPT ![t] = 0]
  /\ UNCHANGED <<gen, cleaner>>

Wait(t) ==
  /\ slot[t] \in {"active", "cleanup_pending", "cleaning"}
  /\ UNCHANGED vars

Next ==
  \/ \E t \in Tasks : Reserve(t) \/ Spawn(t) \/ StartFail(t) \/ CancelStart(t)
       \/ Stop(t) \/ CleanupFail(t) \/ Claim(t) \/ Release(t) \/ Reap(t)
       \/ Destroy(t) \/ Wait(t)

Spec == Init /\ [][Next]_vars

NoHandleWithoutSlot ==
  \A t \in Tasks : slot[t] = "none" => handle[t] = 0

ReservedHasNoHandle ==
  \A t \in Tasks : slot[t] = "reserved" => handle[t] = 0

ActiveHasHandle ==
  \A t \in Tasks : slot[t] = "active" => handle[t] > 0

CleanupHasHandle ==
  \A t \in Tasks : slot[t] \in {"cleanup_pending", "cleaning"} => handle[t] > 0

HandleNotFuture ==
  \A t \in Tasks : handle[t] <= gen

CleaningOwner ==
  /\ \A t \in Tasks : slot[t] = "cleaning" <=> cleaner = t
  /\ (cleaner = NoTask) <=> \A t \in Tasks : slot[t] # "cleaning"

SingleCleaner ==
  \A t1, t2 \in Tasks : slot[t1] = "cleaning" /\ slot[t2] = "cleaning" => t1 = t2

CleanerHasHandle ==
  cleaner = NoTask \/ handle[cleaner] > 0

=============================================================================
