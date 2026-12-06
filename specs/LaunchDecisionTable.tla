---------------------------- MODULE LaunchDecisionTable ----------------------------
EXTENDS Naturals, TLC, LaunchPolicy

VARIABLE input

Inputs == {
  [a |-> TRUE,  p |-> "absent"],
  [a |-> FALSE, p |-> "absent"],
  [a |-> TRUE,  p |-> "present"],
  [a |-> FALSE, p |-> "present"],
  [a |-> TRUE,  p |-> "unknown"],
  [a |-> FALSE, p |-> "unknown"]
}

Init == input \in Inputs
Next == input' = input
Emit == PrintT(<<input.a, input.p, CanRemove(input.a, input.p)>>) /\ TRUE

=============================================================================
