---------------------------- MODULE TaskStateMachine ----------------------------
EXTENDS Naturals, TLC

CONSTANTS Tasks, MaxAttempts

States ==
  {"none", "queued", "starting", "running", "cancelling",
   "succeeded", "failed", "cancelled", "interrupted"}

TerminalStates == {"succeeded", "failed", "cancelled", "interrupted"}
ActiveStates == {"queued", "starting", "running", "cancelling"}

VARIABLES state, current, started, finished, cancelRequested

vars == <<state, current, started, finished, cancelRequested>>

TypeOK ==
  /\ state \in [Tasks -> [1..MaxAttempts -> States]]
  /\ current \in [Tasks -> 0..MaxAttempts]
  /\ started \in [Tasks -> [1..MaxAttempts -> BOOLEAN]]
  /\ finished \in [Tasks -> [1..MaxAttempts -> BOOLEAN]]
  /\ cancelRequested \in [Tasks -> [1..MaxAttempts -> BOOLEAN]]
  /\ \A t \in Tasks :
       current[t] = 0 => \A i \in 1..MaxAttempts : state[t][i] = "none"
  /\ \A t \in Tasks :
       current[t] > 0 => state[t][current[t]] # "none"

Init ==
  /\ state = [t \in Tasks |-> [i \in 1..MaxAttempts |-> "none"]]
  /\ current = [t \in Tasks |-> 0]
  /\ started = [t \in Tasks |-> [i \in 1..MaxAttempts |-> FALSE]]
  /\ finished = [t \in Tasks |-> [i \in 1..MaxAttempts |-> FALSE]]
  /\ cancelRequested = [t \in Tasks |-> [i \in 1..MaxAttempts |-> FALSE]]

StartTask(t) ==
  /\ current[t] = 0
  /\ current' = [current EXCEPT ![t] = 1]
  /\ state' = [state EXCEPT ![t] = [state[t] EXCEPT ![1] = "queued"]]
  /\ UNCHANGED <<started, finished, cancelRequested>>

Dispatch(t) ==
  /\ current[t] > 0
  /\ state[t][current[t]] = "queued"
  /\ state' = [state EXCEPT ![t] = [state[t] EXCEPT ![current[t]] = "starting"]]
  /\ started' = [started EXCEPT ![t] = [started[t] EXCEPT ![current[t]] = TRUE]]
  /\ UNCHANGED <<current, finished, cancelRequested>>

AgentReady(t) ==
  /\ current[t] > 0
  /\ state[t][current[t]] = "starting"
  /\ state' = [state EXCEPT ![t] = [state[t] EXCEPT ![current[t]] = "running"]]
  /\ started' = [started EXCEPT ![t] = [started[t] EXCEPT ![current[t]] = TRUE]]
  /\ UNCHANGED <<current, finished, cancelRequested>>

Complete(t) ==
  /\ current[t] > 0
  /\ state[t][current[t]] = "running"
  /\ state' = [state EXCEPT ![t] = [state[t] EXCEPT ![current[t]] = "succeeded"]]
  /\ finished' = [finished EXCEPT ![t] = [finished[t] EXCEPT ![current[t]] = TRUE]]
  /\ UNCHANGED <<current, started, cancelRequested>>

Fail(t) ==
  /\ current[t] > 0
  /\ state[t][current[t]] \in {"queued", "starting", "running", "cancelling"}
  /\ state' = [state EXCEPT ![t] = [state[t] EXCEPT ![current[t]] = "failed"]]
  /\ finished' = [finished EXCEPT ![t] = [finished[t] EXCEPT ![current[t]] = TRUE]]
  /\ UNCHANGED <<current, started, cancelRequested>>

RequestCancel(t) ==
  /\ current[t] > 0
  /\ state[t][current[t]] \in {"queued", "starting", "running"}
  /\ state' = [state EXCEPT ![t] = [state[t] EXCEPT ![current[t]] = "cancelling"]]
  /\ cancelRequested' =
       [cancelRequested EXCEPT ![t] =
         [cancelRequested[t] EXCEPT ![current[t]] = TRUE]]
  /\ UNCHANGED <<current, started, finished>>

CancelAgain(t) ==
  /\ current[t] > 0
  /\ state[t][current[t]] = "cancelling"
  /\ UNCHANGED vars

TeardownComplete(t) ==
  /\ current[t] > 0
  /\ state[t][current[t]] = "cancelling"
  /\ state' = [state EXCEPT ![t] = [state[t] EXCEPT ![current[t]] = "cancelled"]]
  /\ finished' = [finished EXCEPT ![t] = [finished[t] EXCEPT ![current[t]] = TRUE]]
  /\ UNCHANGED <<current, started, cancelRequested>>

HostRestart(t) ==
  /\ current[t] > 0
  /\ state[t][current[t]] \in {"starting", "running", "cancelling"}
  /\ state' = [state EXCEPT ![t] = [state[t] EXCEPT ![current[t]] = "interrupted"]]
  /\ finished' = [finished EXCEPT ![t] = [finished[t] EXCEPT ![current[t]] = TRUE]]
  /\ UNCHANGED <<current, started, cancelRequested>>

Resume(t) ==
  /\ current[t] > 0
  /\ current[t] < MaxAttempts
  /\ state[t][current[t]] \in TerminalStates
  /\ state[t][current[t] + 1] = "none"
  /\ cancelRequested[t][current[t] + 1] = FALSE
  /\ current' = [current EXCEPT ![t] = current[t] + 1]
  /\ state' = [state EXCEPT ![t] =
       [state[t] EXCEPT ![current[t] + 1] = "queued"]]
  /\ UNCHANGED <<started, finished, cancelRequested>>

Next ==
  \E t \in Tasks :
    \/ StartTask(t)
    \/ Dispatch(t)
    \/ AgentReady(t)
    \/ Complete(t)
    \/ Fail(t)
    \/ RequestCancel(t)
    \/ CancelAgain(t)
    \/ TeardownComplete(t)
    \/ HostRestart(t)
    \/ Resume(t)

Fairness == \A t \in Tasks : WF_vars(TeardownComplete(t))
Spec == Init /\ [][Next]_vars /\ Fairness

CurrentExists ==
  \A t \in Tasks : current[t] > 0 => state[t][current[t]] # "none"

PastAttemptsTerminal ==
  \A t \in Tasks :
    \A i \in 1..MaxAttempts : i < current[t] => state[t][i] \in TerminalStates

NoOtherActive ==
  \A t \in Tasks :
    \A i \in 1..MaxAttempts :
      i # current[t] => ~(state[t][i] \in ActiveStates)

FinishedOnlyTerminal ==
  \A t \in Tasks :
    \A i \in 1..MaxAttempts : finished[t][i] => state[t][i] \in TerminalStates

TerminalFinished ==
  \A t \in Tasks :
    \A i \in 1..MaxAttempts : state[t][i] \in TerminalStates => finished[t][i]

StartedOnlyAfterDispatch ==
  \A t \in Tasks :
    \A i \in 1..MaxAttempts :
      started[t][i] =>
        state[t][i] \in
          {"starting", "running", "cancelling",
           "succeeded", "failed", "cancelled", "interrupted"}

InterruptedImpliesStartedOrCancel ==
  \A t \in Tasks :
    \A i \in 1..MaxAttempts :
      state[t][i] = "interrupted" => started[t][i] \/ cancelRequested[t][i]

CancellingImpliesCancelRequested ==
  \A t \in Tasks :
    \A i \in 1..MaxAttempts :
      state[t][i] = "cancelling" => cancelRequested[t][i]

CancelledImpliesCancelRequested ==
  \A t \in Tasks :
    \A i \in 1..MaxAttempts :
      state[t][i] = "cancelled" => cancelRequested[t][i]

TerminalUnchanged ==
  \A t \in Tasks :
    \A i \in 1..MaxAttempts :
      state[t][i] \in TerminalStates => state'[t][i] = state[t][i]

TerminalStable == [][TerminalUnchanged]_vars

NoQueuedInterrupt ==
  \A t \in Tasks :
    \A i \in 1..MaxAttempts :
      state'[t][i] = "interrupted" /\ state[t][i] # "interrupted" =>
        state[t][i] \in {"starting", "running", "cancelling"}

NoQueuedInterruptStable == [][NoQueuedInterrupt]_vars

Live ==
  \A t \in Tasks :
    \A i \in 1..MaxAttempts :
      (state[t][i] = "cancelling") ~> (state[t][i] \in TerminalStates)

=============================================================================
