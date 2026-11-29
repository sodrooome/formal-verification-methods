------------------------------ MODULE ApplyJob ------------------------------
(***************************************************************************)
(* Incident: user applies to a job once, but the application is recorded  *)
(* twice. The apply handler checks "already applied?", inserts the record, *)
(* then writes to downstream services (profile, preferences). The client   *)
(* (or the gateway) may resend the request on timeout or a double-tap.     *)
(***************************************************************************)
EXTENDS Naturals, TLC

CONSTANTS
    MaxRequests,      \* original request + retries / double-taps
    UseAtomicInsert   \* FALSE = current code, TRUE = proposed fix

(* --algorithm ApplyJob
variables
    sent          = 0,   \* how many identical apply requests the client sent
    appCount      = 0,   \* application rows for this (user, job)
    profileWrites = 0,   \* calls to profile service
    prefsWrites   = 0;   \* calls to preferences service

define
    \* Safety property: one (user, job) never has more than one application
    NoDuplicateApplication == appCount <= 1
end define;

fair process Client = 0
begin
  Send:
    sent := 1;
  MaybeResend:
    while sent < MaxRequests do
      either
        sent := sent + 1;      \* timeout -> retry, or user taps "Apply" again
      or
        goto Done;             \* got a response, stop
      end either;
    end while;
end process;

fair process Handler \in 1..MaxRequests
variables alreadyApplied = FALSE;
begin
  Receive:
    await sent >= self;        \* this handler serves request #self
  Check:
    if UseAtomicInsert then
      \* FIX: INSERT ... ON CONFLICT (user_id, job_id) DO NOTHING
      \* check + insert happen as ONE atomic step in the database
      if appCount = 0 then
        appCount := 1;
      else
        alreadyApplied := TRUE;
      end if;
    else
      \* CURRENT: SELECT first ...
      alreadyApplied := appCount > 0;
    end if;
  Insert:
    if ~UseAtomicInsert /\ ~alreadyApplied then
      \* ... then INSERT in a separate step (the race window)
      appCount := appCount + 1;
    end if;
  UpdateProfile:
    if ~alreadyApplied then profileWrites := profileWrites + 1; end if;
  UpdatePrefs:
    if ~alreadyApplied then prefsWrites := prefsWrites + 1; end if;
end process;

end algorithm; *)
\* BEGIN TRANSLATION (chksum(pcal) = "56098127" /\ chksum(tla) = "eeca990f")
VARIABLES sent, appCount, profileWrites, prefsWrites, pc

(* define statement *)
NoDuplicateApplication == appCount <= 1

VARIABLE alreadyApplied

vars == << sent, appCount, profileWrites, prefsWrites, pc, alreadyApplied >>

ProcSet == {0} \cup (1..MaxRequests)

Init == (* Global variables *)
        /\ sent = 0
        /\ appCount = 0
        /\ profileWrites = 0
        /\ prefsWrites = 0
        (* Process Handler *)
        /\ alreadyApplied = [self \in 1..MaxRequests |-> FALSE]
        /\ pc = [self \in ProcSet |-> CASE self = 0 -> "Send"
                                        [] self \in 1..MaxRequests -> "Receive"]

Send == /\ pc[0] = "Send"
        /\ sent' = 1
        /\ pc' = [pc EXCEPT ![0] = "MaybeResend"]
        /\ UNCHANGED << appCount, profileWrites, prefsWrites, alreadyApplied >>

MaybeResend == /\ pc[0] = "MaybeResend"
               /\ IF sent < MaxRequests
                     THEN /\ \/ /\ sent' = sent + 1
                                /\ pc' = [pc EXCEPT ![0] = "MaybeResend"]
                             \/ /\ pc' = [pc EXCEPT ![0] = "Done"]
                                /\ sent' = sent
                     ELSE /\ pc' = [pc EXCEPT ![0] = "Done"]
                          /\ sent' = sent
               /\ UNCHANGED << appCount, profileWrites, prefsWrites, 
                               alreadyApplied >>

Client == Send \/ MaybeResend

Receive(self) == /\ pc[self] = "Receive"
                 /\ sent >= self
                 /\ pc' = [pc EXCEPT ![self] = "Check"]
                 /\ UNCHANGED << sent, appCount, profileWrites, prefsWrites, 
                                 alreadyApplied >>

Check(self) == /\ pc[self] = "Check"
               /\ IF UseAtomicInsert
                     THEN /\ IF appCount = 0
                                THEN /\ appCount' = 1
                                     /\ UNCHANGED alreadyApplied
                                ELSE /\ alreadyApplied' = [alreadyApplied EXCEPT ![self] = TRUE]
                                     /\ UNCHANGED appCount
                     ELSE /\ alreadyApplied' = [alreadyApplied EXCEPT ![self] = appCount > 0]
                          /\ UNCHANGED appCount
               /\ pc' = [pc EXCEPT ![self] = "Insert"]
               /\ UNCHANGED << sent, profileWrites, prefsWrites >>

Insert(self) == /\ pc[self] = "Insert"
                /\ IF ~UseAtomicInsert /\ ~alreadyApplied[self]
                      THEN /\ appCount' = appCount + 1
                      ELSE /\ TRUE
                           /\ UNCHANGED appCount
                /\ pc' = [pc EXCEPT ![self] = "UpdateProfile"]
                /\ UNCHANGED << sent, profileWrites, prefsWrites, 
                                alreadyApplied >>

UpdateProfile(self) == /\ pc[self] = "UpdateProfile"
                       /\ IF ~alreadyApplied[self]
                             THEN /\ profileWrites' = profileWrites + 1
                             ELSE /\ TRUE
                                  /\ UNCHANGED profileWrites
                       /\ pc' = [pc EXCEPT ![self] = "UpdatePrefs"]
                       /\ UNCHANGED << sent, appCount, prefsWrites, 
                                       alreadyApplied >>

UpdatePrefs(self) == /\ pc[self] = "UpdatePrefs"
                     /\ IF ~alreadyApplied[self]
                           THEN /\ prefsWrites' = prefsWrites + 1
                           ELSE /\ TRUE
                                /\ UNCHANGED prefsWrites
                     /\ pc' = [pc EXCEPT ![self] = "Done"]
                     /\ UNCHANGED << sent, appCount, profileWrites, 
                                     alreadyApplied >>

Handler(self) == Receive(self) \/ Check(self) \/ Insert(self)
                    \/ UpdateProfile(self) \/ UpdatePrefs(self)

(* Allow infinite stuttering to prevent deadlock on termination. *)
Terminating == /\ \A self \in ProcSet: pc[self] = "Done"
               /\ UNCHANGED vars

Next == Client
           \/ (\E self \in 1..MaxRequests: Handler(self))
           \/ Terminating

Spec == /\ Init /\ [][Next]_vars
        /\ WF_vars(Client)
        /\ \A self \in 1..MaxRequests : WF_vars(Handler(self))

Termination == <>(\A self \in ProcSet: pc[self] = "Done")

\* END TRANSLATION 
=============================================================================
