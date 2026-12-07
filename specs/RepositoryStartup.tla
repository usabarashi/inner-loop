---------------------------- MODULE RepositoryStartup ----------------------------
EXTENDS Naturals, TLC

Requests == 1..2
Phases == {"idle", "registered", "preparing", "prepared", "inserted", "starting", "owned", "failed"}
ServiceStates == {"accepting", "stopping", "stopped"}
TaskStates == {"none", "queued", "running", "terminal"}
CheckoutStates == {"none", "request", "runner"}

VARIABLES service, phase, taskState, checkout, slot

vars == <<service, phase, taskState, checkout, slot>>

TypeOK ==
  /\ service \in ServiceStates
  /\ phase \in [Requests -> Phases]
  /\ taskState \in [Requests -> TaskStates]
  /\ checkout \in [Requests -> CheckoutStates]
  /\ slot \in {0} \union Requests

Init ==
  /\ service = "accepting"
  /\ phase = [r \in Requests |-> "idle"]
  /\ taskState = [r \in Requests |-> "none"]
  /\ checkout = [r \in Requests |-> "none"]
  /\ slot = 0

Register(r) ==
  /\ service = "accepting"
  /\ phase[r] = "idle"
  /\ phase' = [phase EXCEPT ![r] = "registered"]
  /\ UNCHANGED <<service, taskState, checkout, slot>>

AcquireSlot(r) ==
  /\ service = "accepting"
  /\ phase[r] = "registered"
  /\ slot = 0
  /\ slot' = r
  /\ phase' = [phase EXCEPT ![r] = "preparing"]
  /\ UNCHANGED <<service, taskState, checkout>>

Prepare(r) ==
  /\ service = "accepting"
  /\ phase[r] = "preparing"
  /\ slot = r
  /\ phase' = [phase EXCEPT ![r] = "prepared"]
  /\ checkout' = [checkout EXCEPT ![r] = "request"]
  /\ slot' = 0
  /\ UNCHANGED <<service, taskState>>

Insert(r) ==
  /\ service = "accepting"
  /\ phase[r] = "prepared"
  /\ phase' = [phase EXCEPT ![r] = "inserted"]
  /\ taskState' = [taskState EXCEPT ![r] = "queued"]
  /\ UNCHANGED <<service, checkout, slot>>

StartRunner(r) ==
  /\ service = "accepting"
  /\ phase[r] = "inserted"
  /\ phase' = [phase EXCEPT ![r] = "starting"]
  /\ taskState' = [taskState EXCEPT ![r] = "running"]
  /\ UNCHANGED <<service, checkout, slot>>

FinishLaunch(r) ==
  /\ service = "accepting"
  /\ phase[r] = "starting"
  /\ phase' = [phase EXCEPT ![r] = "owned"]
  /\ checkout' = [checkout EXCEPT ![r] = "runner"]
  /\ UNCHANGED <<service, taskState, slot>>

FailPreLaunch(r) ==
  /\ service \in {"accepting", "stopping"}
  /\ phase[r] \in {"registered", "preparing", "prepared", "inserted"}
  /\ phase' = [phase EXCEPT ![r] = "failed"]
  /\ taskState' = [taskState EXCEPT ![r] = IF taskState[r] = "none" THEN "none" ELSE "terminal"]
  /\ checkout' = [checkout EXCEPT ![r] = "none"]
  /\ slot' = IF slot = r THEN 0 ELSE slot
  /\ UNCHANGED service

ShutdownStart ==
  /\ service = "accepting"
  /\ service' = "stopping"
  /\ UNCHANGED <<phase, taskState, checkout, slot>>

RunnerExitEarly(r) ==
  /\ service \in {"accepting", "stopping"}
  /\ phase[r] = "starting"
  /\ phase' = [phase EXCEPT ![r] = "failed"]
  /\ taskState' = [taskState EXCEPT ![r] = "terminal"]
  /\ checkout' = [checkout EXCEPT ![r] = "none"]
  /\ UNCHANGED <<service, slot>>

StopOwned(r) ==
  /\ service = "stopping"
  /\ phase[r] \in {"starting", "owned"}
  /\ phase' = [phase EXCEPT ![r] = "failed"]
  /\ taskState' = [taskState EXCEPT ![r] = "terminal"]
  /\ checkout' = [checkout EXCEPT ![r] = "none"]
  /\ UNCHANGED <<service, slot>>

ShutdownComplete ==
  /\ service = "stopping"
  /\ \A r \in Requests : phase[r] \in {"idle", "failed"}
  /\ slot = 0
  /\ service' = "stopped"
  /\ UNCHANGED <<phase, taskState, checkout, slot>>

Next ==
  \/ (service = "stopped" /\ UNCHANGED vars)
  \/ ShutdownStart
  \/ ShutdownComplete
  \/ \E r \in Requests :
       \/ Register(r)
       \/ AcquireSlot(r)
       \/ Prepare(r)
       \/ Insert(r)
       \/ StartRunner(r)
       \/ FinishLaunch(r)
       \/ FailPreLaunch(r)
       \/ RunnerExitEarly(r)
       \/ StopOwned(r)

Spec == Init /\ [][Next]_vars /\ WF_vars(Next)

CheckoutOwner ==
  \A r \in Requests :
    (checkout[r] = "request" => phase[r] \in {"prepared", "inserted", "starting"})
    /\ (checkout[r] = "runner" => phase[r] = "owned")
    /\ (phase[r] = "prepared" \/ phase[r] = "inserted" \/ phase[r] = "starting" => checkout[r] = "request")
    /\ (phase[r] = "owned" => checkout[r] = "runner")
    /\ (phase[r] = "failed" => checkout[r] = "none")

SlotAccounting ==
  \A r \in Requests :
    (slot = r) <=> phase[r] = "preparing"

ShutdownSafe ==
  service = "stopped" =>
    /\ \A r \in Requests : phase[r] \in {"idle", "failed"}
    /\ slot = 0
    /\ \A r \in Requests : taskState[r] \in {"none", "terminal"}

AcceptedEventuallySettles ==
  \A r \in Requests :
    (phase[r] # "idle") ~> (phase[r] \in {"owned", "failed"})

ShutdownEventuallyStops ==
  (service = "stopping") ~> (service = "stopped")

=============================================================================
