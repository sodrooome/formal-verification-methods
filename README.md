## Formal Verification Examples

An example of how to apply formal verification with TLA+, the way we use it at my workplace. The example is a user journey where a user applies for a job once, but the application ends up recorded twice. That duplicate violates the invariant in the TLA+ spec

### Steps to Reproduce

Run the TLA+ model first on its own, then run `test_apply_idempotency.py`. To run the model by yourself

```bash
java -cp tla2tools.jar pcal.trans -nocfg ApplyJob.tla                    # translate PlusCal into TLA+
java -cp tla2tools.jar tlc2.TLC -config ApplyJob.cfg ApplyJob.tla        # finds the bug
java -cp tla2tools.jar tlc2.TLC -config ApplyJobFixed.cfg ApplyJob.tla   # checks the fix
```

After that, you can run the *actual* API test against the upstream service. In this example it points to the "bulk apply" job endpoint. pytest is enough here (use whatever test framework your company uses)

The test reads its settings from a `.env` file: `BASE_URL`, `JOB_ID`, `USER_EMAIL`, `USER_PASS` and `PLATFORM_ID`.

```bash
pytest test_apply_idempotency.py -v
```

### What the model covers

- **Client** -> sends "apply job", and may send it again because of a server timeout, a retry, or user behavior such as accidentally tapping the "Submit" button twice
- **Handler** -> the backend service reads whether the user has already applied, writes the record to the database, and then calls the profile service, the user preferences service and so on
- **Rule** -> `NoDuplicateApplication` must never be violated. In the API test, this is checked by comparing the apply responses against the user's applied job list

The handler logic is what matters, as the snippet below shows

```tla
Check:
 if UseAtomicInsert then
   if appCount = 0 then appCount := 1; \* one atomic DB step
   else alreadyApplied := TRUE; end if;
 else
   alreadyApplied := appCount > 0; \* SELECT ...
 end if;
Insert:
 if ~UseAtomicInsert /\ ~alreadyApplied then
   appCount := appCount + 1; \* ... then INSERT (race window)
 end if;
```

The figure below shows that each request runs the handler independently and concurrently, while the check and the insert are separate steps

![](asset/flow.png)

### What TLC found

1. The client sends the first request -> the service times out and the client sends a second request (or the user taps again)
2. Handler 1 checks and finds no application record yet
3. Handler 2 checks and also finds none, because handler 1 hasn't inserted yet
4. Handler 1 inserts, so the count is 1
5. Handler 2 inserts, so the count is 2 -> **duplicate**

The bug is the gap between the check and the insert. The downstream writes (profile, preferences services) make it more likely, because they slow the request down. That causes client timeouts, and timeouts cause retries.

The fix (`UseAtomicInsert = TRUE`) merges the check and the insert into one atomic database step, for example: `INSERT ... ON CONFLICT (user_id, job_id) DO NOTHING`, so there is no window left for a second request to slip through.

### Model Checking Results

These results come from running TLC on the configs in this repo. Depth is the number of state transitions a behavior takes from the initial state. TLC searches breadth-first, so the counterexample it reports is the shortest one: **it takes 9 steps for the race to show up**, which is exactly the kind of interleaving that is hard to hit by hand or in a functionality/regression test.

| Config            | Settings                                   | Result                                                 | States                                     |
| ----------------- | ------------------------------------------ | ------------------------------------------------------ | ------------------------------------------ |
| ApplyJob.cfg      | MaxRequests = 3, UseAtomicInsert = `FALSE` | Invariant violated (NoDuplicateApplication) at depth 9 | 161 distinct (stopped at first error)      |
| ApplyJobFixed.cfg | MaxRequests = 3, UseAtomicInsert = `TRUE`  | No error found                                         | 997 distinct, full search depth of 20      |

With `MaxRequests = 2` the results are 64 distinct states (violation at depth 9) and 117 distinct states (no error, at depth 14)

### Limits of the current model

- **No crashes**: a handler *may* crash after inserting the application record but before calling the profile service, so the profile is never updated. The model doesn't cover this
- **Weak invariant**: only `appCount` is checked, so a system that never inserts anything would also pass
- **Idle handlers**: if the client stops after sending one request, handler 2 waits forever. It would be better to spawn handlers only for requests that were actually sent
- **No idempotency key**: the API test (`test_apply_idempotency.py`) sends an `idempotency-key` request header, but the TLA+ spec doesn't model it
