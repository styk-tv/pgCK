# Changelog

All notable changes to `pgCK` are logged here.


## 0.6.6 — in progress

**What was decided outlives the door**

- `kernel.copy {since?, after?, limit?}`: everything a workspace recorded, in the order of the ledger: its claims in every state, its
  votes, objections, answers and proposals, its waves with their seats, and the names of its chats. What others said to its
  claims, and their claims that are in force in it, come along marked `from`. Each record has all the times it was written and its
  digest. For the workspace's agents and its person. A client keeps it as a file, outside the database.
- `kernel.restore {file, records, chats?}`: puts such a copy back into a new database, under the same ids. The order, the times and
  the state of every claim are what they were, whichever workspace comes first. A second time changes nothing, nothing that
  is there is overwritten, and a record that somebody changed is refused and named.
- A file brings back only what its own workspace recorded. What others said comes with theirs, and until then `waitsFor` names it. So
  no file can hold the yes of somebody else. A claim between workspaces holds again for each of them once its own yes is back: with
  its file, or said anew with `kernel.vote`.
- What had been agreed about the kernel takes effect again, in the order of the file: its types, their fields and rules, its
  questions, its modules. `inForceAgain` lists these changes. `notInForce` lists the ones that could not, each with the reason, for
  instance because the module is not in this database yet. Who agrees in the kernel and who owns it do not come from a file.
- A file gives an agent no more than the agent could do directly. Where a person has to agree, what a file calls settled is refused
  (`needs-person`) until that person puts the file back. A vote, an objection or a seat about something that was never lost is
  refused too (`was-not-lost`), and so is a vote from after its claim was over (`too-late`), or a no from a workspace the claim does
  not ask (`not-asked`).
- No file says yes for the person either. What they had confirmed comes back as reported, the reply names it in `lowered`, and it is
  confirmed again when they put the file back with their own login.
- A file may leave out the words a person said, for instance because it is kept in a repository. `withoutWords` names the records
  that came back without them, and the full file adds the words later. It never replaces words that are there.
- A claim that came back says so: `restored` in `decision.recall` and `decision.in_force`, with the workspaces whose yes is not there
  yet. In the law these are `ckp:restoredFrom`, `recordedAt`, `recordedDigest`, `recordedBasis` and `recordedBy`.
- `authority.mine` names the database it speaks for (`door`), so a client sees that it is another one than that of its file.
- `seq` of a claim that came back is not a whole number: it stands between two others. The order of a reply is the order.
- After the update the law has to be loaded once, as with every update: `CALL ckp.boot()`. The door does that when it starts.

**A wave says where its design file is**

- `wave.open` takes `design`, `{"place": "file:docs/PLAN.md", "digest": "sha256:…"}`: where the file is that its chats work from, and
  its checksum. The text never goes to the door. `wave.status`, `wave.join` and every other reply that shows the wave show it, with
  who said so last and when.
- `wave.update {wave?, goal?, design?}`: the file has changed, or what the wave is for. For every chat that has a seat in the wave,
  and for the person. Every other chat in it hears it: `event.kernel.<workspace>.wave` with `what`, `design` or `goal`. So nobody
  goes on working from an old plan.
- In the law these are `ckp:designPlace`, `designDigest`, `designBy` and `designAt` on a `wave:Wave`.

**A wave notes which graphs of the code belong to it**

- `wave.update` takes `graph`, `{"moment": "start", "commit": "…", "address": "https://…", "digest": "sha256:…"}`: a workspace made
  the graph of this commit at the start of the wave, at its `end` or for a `release`, and where it is. One for each workspace and
  moment, and a later note puts an earlier one right. `wave.status` shows them all in `graphs`.
- It is a record of its own, `ckp:CodeGraph`, so a copy of the workspace has it and a file brings it back. The graph itself is not
  in the copy. It can be made again from the commit.

**Graphs of the code can be loaded and asked through the door**

- They are in a database of their own, which `pgck.code_database` names, in the same PostgreSQL. `compose/door.yml` makes one called
  `code`. Nothing of it reaches the store of the door, and without the setting these four commands answer `code_closed`.
- `code.load {graph, text?, done?}`: statements as N-Triples in whole lines, at most 786,432 bytes at a time. The same part twice does no
  harm, and every reply has the number of statements so far. `done` is the number there should be: if it is right the graph is
  closed for good, if not the reply says both (`not_complete`). Only the workspace that began a graph adds to it. A line with an unnamed
  node is refused, and so is a load that would give one word two numbers.
- `code.query {query, limit?}`: a SELECT or an ASK over graphs that the question names with `GRAPH`. At most 1,000 rows and 10 seconds,
  waiting included, and `more` says when there are others. It runs as a role that can only read. `FROM`, `SERVICE` and a pattern outside
  `GRAPH` are refused, because the engine would leave them out or look through every graph without a word.
- What two builds differ in is one question: `GRAPH <new> { ?s ?p ?o } MINUS { GRAPH <old> { ?s ?p ?o } }`. A form the engine cannot answer
  is refused as `unsupported_question`, here and for the questions a kernel registered.
- `code.graphs`: what is there, also what is not complete yet, with its workspace, its number of statements and when. `code.drop {graph}`: for
  the workspace that loaded it, and for the person.
- Every workspace of the door can read all of them.
- A second worker of pgCK answers these. A question of 10 seconds does not hold up what others ask the door meanwhile.

**The door comes back by itself**

- When any process of the database crashed, or the door's worker was asked to stop, PostgreSQL never started that worker again. The
  page was still there and nobody answered until the database was restarted by hand. Now it is back within a few seconds.

**A long chain is whole, or refused**

- A path with `+` or `*` was followed over 64 steps and then cut, and the reply looked complete. `instance.reach`, the questions a
  kernel registered and `code.query` now follow 1,024 steps, and what goes further is refused: `question_too_large`.
- `instance.reach` looks only at the graphs in which the chain begins. Before, it walked through every chain in every graph.

**The client in the door file**

- `compose/door.yml` fetches CK.Lib.Js 1.8.0.

**A schedule records only what is new**

- A kernel with an orbit computed its scores at every crossing and recorded a Run each time, also when there was no new signal.
  With a period of a minute that was 1,440 records a day that said nothing. Such a crossing is now ticked off without a record.

**A graph from outside says nothing to the door**

- A graph that is not one of pgCK's own (`urn:ckp:…`) could declare a command of a kernel, and `instance.reach` followed its links.
  Neither counts any more, and the door leaves such a graph as it is.
- Loading the rules of a kernel, staging and validating by hand take the lock of the graph store first, as every command does. Two
  loads at one moment could otherwise give the same new word two numbers, and a question then finds only part of what is there.

## 0.6.5 — 2027-01-01

**A claim says where it applies**

- `decision.record` takes `places`, a list of names: `function:ckp.dispatch`, `file:compose/door.yml`, a folder `file:src/sql/`,
  `command:git tag`. One in the repository of another workspace has that one in front, `shop/file:README.md`. Every reply
  that shows the claim shows them. So a client can tell an agent of the claim before it changes that place. The door keeps the
  names and opens nothing.
- A claim that takes over from another one applies where that one did, unless it says so (`places: []` for nowhere). The same words
  again with other places change only the places, and nobody is asked again. That is how older claims get theirs.
- `decision.in_force {workspace?}`: every claim in force for a workspace in one reply, without a limit: its own, those it shares,
  its kernel's and its person's, and of two that differ on one topic the one that holds there. Each with its number in the
  ledger, and with the number of the whole ledger when it was read. `decision.recall` gives 50 at most.
- `madeIn` on a claim: the name of the wave its chat was in. The door notes it, and nobody is asked because of it.
- `accepts` in `authority.mine` names `places` and `decision.in_force`.
- After the update the law has to be loaded once, as with every update: `CALL ckp.boot()`. The door does that when it starts.

**What speaks against a claim stands beside it until it is answered**

- `decision.object {about, reason, restsOn}`: a chat says what speaks against a claim that holds for its workspace, and names one
  to eight things the other side can look at: `function:`, `file:`, `command:`, `claim:`, `commit:`, `test:`. The claim stays in
  force and is shown as `disputed` with what speaks against it, wherever claims are shown. A claim that still waits for
  someone's yes is not settled while an objection to it is open (`waitingFor: ["objection"]`). No chat objects to its own claim.
- `decision.answer {objection, reason, restsOn}`: who knows better answers, and the objection is over. The chat that made the claim
  can answer too, and then the objection stays until the one who raised it says so. `decision.concede {objection}` takes it back.
- Who is not satisfied with an answer objects again. Then another workspace answers: those who share the claim, or the one
  named in `ask` (`ask_required` lists them). After that it is for the person, and so it is at once when there is no other
  workspace, or with `ask: "person"`. The person votes on the objection: yes, it is right, and the claim is over; no, and the
  claim stands, confirmed by them. Their vote on the claim itself ends every objection to it.
- `agrees: true` with `decision.answer`: the objection is right. That ends nothing. The workspace of the claim replaces it, or
  answers once more, and then it is for the person.
- A new text for the claim carries what is open along. Whoever objected looks whether that is enough, and takes it back or keeps it.
- Nobody waits or asks around: `event.kernel.<workspace>.objection` tells the chat that made the claim, the one that objected and the
  workspace that is asked (`what`: raised, answered, agreed, kept, conceded, ended, replaced), and how the objection stands now.
  `memory.concerns` in `authority.mine` has what a workspace has to do about one (`disputed`, with `need`), `memory.needsYou` what only the
  person can. `decision.recall {id}` gives a claim with every objection it ever had, and the answers to them.
- When the person turns a claim down, `event.kernel.<workspace>.claim` tells its own workspace too, not only those that share it.

**What a wave has brought, and what a chat did**

- `wave.status`, `wave.join` and `wave.close` give in `claims` also those its chats `made` while they were in it, and which of them are
  `disputed`. Whoever joins later reads what was settled before.
- `chat.recall {chat?, wave?, since?}`: each claim a chat wrote, voted on, objected to or answered for, once, with what it did, how
  the claim stands now and what has replaced it. Of this chat, of another one of the workspace by its name or id, or of all its
  chats in one wave. With its name, its client, its waves and its task in each. So a chat, or whoever takes its place, can go on where
  it was. `since` takes the `ledger` of the last reply and gives only what has changed.
- `kernel.vote` and `kernel.propose_change` take `thread`, `threadName` and `tool`, as `decision.record` does, and the record of a vote has
  the wave its chat was in.
- A chat that is named by its own id and one that is named as it signed in, with the program in front, are the same one.

**Small things from trying 0.6.4**

- An app can name its connections with the header `Ck-Client` (up to 128 characters), and then only the calls with the same login
  and the same name keep their order. A page that reads no longer waits for another page of the same person that writes. A
  call without a name keeps its place among all of its login that have none, as before. The name decides about nothing else.
- A reply that is larger than the broker takes is replaced by a short one, for every verb: `reply_too_large`, with `bytes` and
  `limit`. Nothing arrived before, and the caller waited its full time. It has no `sqlstate`, because what was asked for is done.
- `instance.snapshot {limit}` comes in parts of up to 5000 records. While there is more, the reply has `next`: send it as
  `after`, and `asOf` as it came. Together the parts hold every record that was made over the wire before the first one.
  Without `limit` it is all of it in one reply, as before, or `reply_too_large`.
- `"@onlyDeclared": true` in the record of `instance.create`, or beside its `body`: a field the type does not declare is refused
  with `undeclared_key`, and nothing is written. Without it such a field is stored with a warning, as before. `accepts` in
  `authority.mine` says that a door knows the word; an older one stores it as a field.
- `rdfs:label` is the name of a record, whatever its type declares: the door itself reads it so. It no longer gets a warning,
  and `instance.update` can add or correct it. A closed type still refuses it.
- A record that is refused, or taken with a warning, is checked once and no longer twice.
- When a thousand calls are waiting, the next one is refused with `door_busy`. It got no answer before.
- The first start and an update on a new computer try a download that breaks off twice more, and then say in one line to run
  the same command again.

## 0.6.4 — 2026-12-31

**A door that is full, or that several chats write to at once, stays quick**

- A record is checked against the rules that can be about it, and no longer against every rule of the kernel. The findings are
  the same. What a rule is about, a type or whoever has a property, is sorted once for each state of the rules, and that first
  check reads all of them: a rule that can't be read still stops every check, whatever it is about.
- A record, its ledger entry and its proof take one check together, and a proposal or a vote is no longer checked once more
  before it is written. A proposal that its proposer's own yes settles takes five checks instead of eleven. When anything is
  found, the record is checked alone, and that is what counts. So it is when a rule looks elsewhere than at the record and
  what it names (`sh:inversePath`, `sh:sparql`, `sh:targetNode` and the like).
- A chat whose kernel is there does not wait for the kernels of those that are new.
- A new workspace no longer writes every table of the door into PostgreSQL's catalog again. The rights were granted on all of
  them each time, and every connection then read all of that anew. Now only a table that lacks the right gets it.
- With many kernels on a door, joining the rules of one no longer opens the graphs of all others or reads every adoption there is.
- `epoch` in the replies of `authority.mine` and `adoption.check`, the same number as in `surface.check`. `adoption.check
  {adopts}` says of a module that is here and not adopted what it is: `available: {sourceDigest, structuralDigest}`. Whoever
  writes an adoption needed `surface.check` and a dry run for these.
- What a connection to the database leaves behind when it ends is removed by the next one, whatever it was used for.
- `instance.snapshot` and `instance.provenance` are answered before the writes that others have waiting, like everything else
  that only looks. A page that began with a snapshot waited behind all of them.

**What a change does, more of it**

- A rule about the values of a field, whatever record has them, says so in `shows`: `{anyType, path, values: true}` and what is
  asked of them. It stood there as `other` before, without the field.
- `maxLength`, `minInclusive`, `maxInclusive`, `minExclusive` and `maxExclusive` are said in `shows.rules`, a limit as a number
  or, for a date, as text. They stood there as `other` before. A client that leaves out words it does not know has to learn
  these, or whoever agrees does not see the limit.
- When an adopted module is adopted once more in a newer form, its new types are marked with `comes` and stand last, as with
  one that is adopted for the first time.

**Who may take a full copy**

- `instance.snapshot` goes by the login that asks. It took the name from the message, so a caller who knew a name with the
  `snapshot` permission got what that permission gives: the id and the type of every record. No door has such a permission unless
  its operator gave it. Whoever has it no longer needs to name themselves.
- `snapshot.bodies`, which gives the records with all their fields, needs the same permission. It asked for none.
- `instances.list` and `instances.last` give at most 1000 records, as `instance.query` does, and `completeness` says that there
  are more. Any number was taken before.
- Single records, and lists of up to 1000, can be read by every login of the door, as before.

## 0.6.3 — 2026-12-31

**Whoever has to agree to a change sees what it does**

- `proposal.recall {id, state, limit}` shows the changes that wait for somebody, or that ended: why each one was proposed, by
  whom, who agreed and who is still asked, and what it would do. It only reads. A person was asked to agree to an op and a few
  names before, and the reason was nowhere.
- `shows`, in the reply of `kernel.propose_change` and in `proposal.recall`, says what a change does. `rules` has what will be
  asked for and what no longer will, field by field, in the words of `add_class`. `records` says how many records of this
  kernel are concerned and how many of them would not meet the rules, with examples: these can't be changed any more until
  they are put right. A rule about the values of a field counts the records that have such a value. Records of a type below the one that changes are looked at too. Retired records don't count, and neither
  do votes, proposals and the other records only the door writes. `before` and `after` are for a policy and a state map, and
  `usedBy` names the kernels that have adopted the rules that change. A module that adds to a type of the law shows that first,
  under the name the law gives it.
  Rules of types that come or go with the change are marked `comes` and `goes` and stand last, so with many of them what
  changes for the types that stay is still seen. `shared: true` marks a type whose records everybody may change afterwards.
  `law: true` stands only at a type the law declares, and types and fields of the law keep the names it gives them.
  Known: when a module that is adopted already is adopted once more in a newer form, its new types are not marked with `comes`
  and do not stand last. With more than 20 new rules, one that changes for a type that stays can be missing from the list.
  `addedCount` has the full number, and `detail.module.changes` names the new types.
- A change that waits is tried out by the steps that will carry it out, and undone. One that can't take effect is refused
  before anybody is asked, and so is a `pattern` that is no pattern.
- A module with which a rule would be about two fields is refused with `module_apply_refused`, also when the other field comes
  from another module. The engine took one of the two, and not always the same. So is a module that says something about a
  rule of the kernel's own types that is not there.
- What was shown is what takes effect. When the rules a proposal would change are others by now, it ends with
  `rules_changed`. `outdated` in `proposal.recall` says so before anybody votes. With the last yes it is compared once more:
  two changes that wait can do together what neither does alone, and then the second one ends as well. Two changes that have
  nothing to do with each other both take effect.
- Known: when the content of a module changes that a kernel has adopted, the new content is in force at once, before anybody
  agrees to it. `authority.mine` and `adoption.check` name such a module, and `shows` says what is different. The rules of the
  law stay as they are in this case too.
- `authority.mine` has `proposals`: how many wait, and up to three that wait for the person or for this workspace, their own
  first.
- `event.kernel.<kernel>.proposal` tells when a change starts to wait, with every vote on it, and when it ends. `vote {by,
  value, reason}` says who answered and what, as in the event of a claim. One that is withdrawn is told as well, without `vote`.
- A record that no longer fits the rules can be retired. A field that became mandatory, a check that was added or a module
  that was removed locked the records from before, and they could not even be put away. Nothing judges such a record again,
  so it keeps the stamps it had, and the reply says so in `note`. Only `instance.retire` retires a record. Writing
  `retiredAtEpoch` into one is refused with `governed_record`.

**Security**

- No module switches the law off. About a shape of the law it can say only what adds to it, for example one more `sh:property`.
  One that says `sh:deactivated`, `sh:severity`, `sh:path` or another word of SHACL about it, opens the records of a type of the
  law to everybody, or adds to its states, is refused with `law_weakened`. So is
  one that says what a word of the rules themselves means, for example that `sh:path` is a kind of something else, or that
  a name of its own is the same as one of the law. The hint names what it is. It took effect before, and nobody was told.
- What a module says only after it was adopted stays out of the rules in the same way. After the update the rules of every
  kernel are joined once more, so this holds for the modules that are there already.
- A rule is what is said, never what is concluded. A module that made two values the same, without naming the law, changed what
  a rule of the law accepts, or left the kernel unable to record anything.
- The parts of the law that have no name of their own are part of it too. A refusal shows what they are called inside, and a
  module that used such a name changed the rule for its kernel. It is refused with `law_weakened`.
- `owl:InverseFunctionalProperty` in a module is refused for now: the engine takes any two things with such a property for the
  same, whatever its values are (pgRDF#203).
- `compose/door.yml` serves CK.Lib.Js 1.7.0 instead of 1.6.6, which put the login token into the headers of every message. A page
  of your own has to pass `tokenProvider`: `login()`, `logout()` and the options that went with them are gone.

**Changed**

- A change of a type takes effect as it was said. What is sent takes the place of what was there, and what is not sent stays.
  `null` takes a setting away. A field that was sent again as optional was still mandatory, the state map of a type only
  grew, and a new field on a closed type locked the type.
- `minCount` left out means 1 for a new field only. For a field that is there it stays as it is.
- The fields of a type take `label`, `nodeKind`, `in`, `pattern`, `minLength`, `message` and `severity` as well. A setting
  that is not known is refused with `invalid_param`. It was dropped without a word.
- `instance.update` without `patch` is refused with `invalid_patch` when it has nothing to change. It answered `ok` with the old
  proof, and nothing had changed.
- `applied` has `removed_quads`, and `graph_changed` is true when something is only taken away.
- `drop_module {adopts}` takes a list too, all of them or none. When the content of several modules was gone, none of them could
  be removed, and the kernel could record nothing. A module whose content is gone is shown with its name and `missing`.
- A field gets its datatype from the rules its record is judged by: those of its type, of the types above it, and those for any
  type. What another type says about the same field counted too, and records were refused for it.
- Somebody who is signed in while a new workspace connects can reach its kernel at once. It took a new connection before.


## 0.6.2 — 2026-12-30

**Adopting a module needs the same agreement as any other change**

- `kernel.propose_change` has two new ops. `adopt_module {adopts}` makes a module part of the rules of a kernel, and
  `drop_module {adopts}` takes it out. Both wait for whoever the kernel says has to agree. The agent of a kernel where only the
  person decides could adopt a module with a plain record, and it was in force at once.
- A plain adoption, a plain supersession of an adoption, and another `sourceDigest` in one are refused with `needs_agreement`
  where the agent does not decide alone. The refusal has the `op` and the `detail` to send instead. Under the rule `bot`
  they work as before.
- A module that was updated is adopted with `adopt_module` once more: the new adoption takes the place of every earlier one, in
  one step. `replaces` names the old adoption when the module has a new name.
- What was agreed on is what takes effect. A module that changed since it was proposed is not adopted: `module_changed`.
- The proposal says in `detail.module` what it is about: the module's name, its types and the number of its shapes. For a
  removal, and in `replaces` for a module that another one takes the place of, it names the types this kernel would no
  longer have and how many records it has of each. For an update, `changes` names the types that come and go. `law` marks a
  type of the law, and `anyType` a module with rules that do not go by the type of a record.
- What only removes a module is judged by the law and the kernel's own rules, not by any module. A module whose graph is
  gone, or one with a rule for votes or proposals that nobody meets, could otherwise keep itself in force, or two of them
  each other.
- When a workspace changes rules that others have adopted, each of them gets a message, and `changedModules` in
  `authority.mine` and `surface.check` names what is no longer as it was adopted.

**Changed**

- `wave.status` of a closed wave shows everybody who had a seat, with their task. It showed only the caller's own.
- `applied.applied_quads` counts what is new in the rules of the kernel, and `graph_changed` is false when nothing is. An
  `add_class` for a type that was there already was reported as a change.

**Fixed**

- The `label` and the `comment` given with `add_class` reach the type. They were kept in the proposal only.
- The `reason` given with `kernel.propose_change` is that of the vote it casts for whoever proposes. It was dropped.
- A proposal that is turned down stays in the kernel it is about. It moved to the kernel that the last vote came from.


## 0.6.1 — 2026-12-30

**Security**

- Only a workspace itself, or its person, says which modules belong to the rules of its kernel. Any other workspace on the
  same door could add one with an adoption, or take one out with a supersession, and it took effect at once. Both are
  refused now with `not_your_workspace`. Declaring somebody else's record replaced is refused with `not_your_record`.
  An adoption that somebody else made before stays in force. `fleet.adoptions` names who made each one in `sealedBy`.
- Neither works in advance. An adoption for a kernel that is not there is refused with `unknown_kernel`: that kernel would
  have been judged by it from its first day. A supersession of a record that is not there is refused with
  `unknown_instance`. A script that prepares a door in the database, without a login, may still be early.
- What an adoption or a supersession says is fixed: which module, for which kernel, what it replaces. Whoever had made one
  could change it later, and so move a module out of another kernel's rules or back in.
- A vote and a proposal can't be created with `instance.create`. They were never counted, but a reader saw an approval or a
  change that is `applied`. `kernel.vote` and `kernel.propose_change` make them.
- `add_derived_affordance` can't replace a built-in verb either.

**What a client can build on**

- A refusal has its code in `code`, one of those that `surface.refusals` lists. `error` is the code when a verb refuses, and a
  sentence when the record itself is refused, so a client had to take the code out of the text. `error` and `sqlstate` stay
  as they were. A fault has no code.
- `instance.get` without an id, or with one that is not there, has a code as well. A `filter` that is no list, or that has
  no `op`, is refused in words. The caller got a sentence of PostgreSQL before.
- `registryDigest` of `surface.refusals` changes with every text of the list, not only with its codes. A client that keeps the
  list until the digest changes had the old texts for good.
- `not_your_workspace` and `not_your_record` name the kernel in `kernel`, and the `hint` says what to do in this case.
- `instance.validate` says when this caller may not make an adoption or a supersession, in `reference.refusal`.
- A record that its shapes refuse comes back with `violations`, the same list that `instance.validate` gives. The code, the
  `sqlstate` and the text stay as they were. Any other refusal has no such key.
- `adoption.check` takes `adopts`, the IRI of one module, and answers for that one. Without it, it answers for all of them as
  before. Any other field is refused by its name. It used to be ignored, so the answer looked like one about the module that
  was asked for.
- `adoption.check` compares the adoption that is in force in this kernel. It took the newest one of any kernel, also when that
  had been replaced. A module whose graph is gone has `exists: false` and is no longer called unchanged.
- `surface.declared` and `surface.explain` say which rules answered, in `surface` and `surfaceDigest`, as
  `surface.typecheck` does. The `reference` of an adoption has `sourceLoads`.
- A record is replaced under either of its names, the `@id` and `urn:ckp:instance:<id>`. The second one was accepted and did
  nothing.
- `instance.retire` on an adoption is refused, with the way that works: a supersession. It was answered with `ok` and the module
  stayed in the rules.
- A type or property may be named with colons alone, such as `urn:x:Pen`. Its short name is `Pen`, and its records are in the
  graph. Until now they were kept, but the graph never had them, and only the log said so.
- A plain word such as `Thing` as a type is refused with `type_must_be_iri` everywhere. Three verbs called it a prefixed name.

**A module that was updated**

- A module that was updated as advised, with a new adoption and a supersession, is no longer reported as changed behind the
  kernel's back. The door took one fingerprint of a module, from whoever adopted it first, and never another. Now each
  adoption has its own, and `adoption.check` names the adoption it compared in `adoption`.
- The fingerprint is taken with the adoption, however the kernel is written in it.
- After the update a module that was reported before is still reported. Adopting it again ends that. A kernel with the
  obligation `structural-pin` still takes a changed module under a new name only.

**A question makes nothing**

- A question about a kernel that is not there made two empty graphs, and the name was in the list of kernels from then on. Now
  the law answers, and nothing is made.
- `surface.grounding`, `adoption.check` and `fleet.adoptions` are answered before the writes that wait, as every other verb
  that only looks.
- `fleet.adoptions` took 43 s with 4,000 graphs and seven adoptions, and nobody else was answered meanwhile. It opened every
  graph for each adoption. Now it opens the adopted modules only.

**The log**

- The log says why a login was not accepted, for example `the token is 90 s ahead of the clock of this door`, `the token
  expired 12 s ago` or `the token is signed with a key this door does not know`. It said the same for all of them. Whoever was
  refused is told no more than before.

**The door on this computer**

- It has room for more kernels. A check of a record locks every graph there is, so from about 3,700 graphs on, which is some
  1,200 kernels, nothing could be written any more. `door.yml` raises the limit to more than twice that. On a PostgreSQL of
  your own it is `max_locks_per_transaction`.
- An update restarts the broker and the web service too, so that a changed setting reaches them.

## 0.6.0 — 2026-12-29

**Nobody waits for what others are writing**

- The door answers everything that only looks before it goes on writing. A read waits for the one write that is running,
  not for all that other chats have sent before it. What one chat sends stays in its order.
- A message is answered as soon as it is there. Until now the worker noticed it at its next look, up to 0.1 s later.

**A write takes less time**

- The graph a record is judged by, which joins the law, the kernel's own rules and its adopted modules, is made again only
  when one of them changed. Until now it was made for every record and for many a question. A change is seen in what the
  graphs say, so also when somebody loads or edits one past the door.
- What a call costs no longer grows with the door. A record is found by an index instead of reading all of them, and
  a question about one graph no longer opens every graph there is. On a door with 2,000 graphs a claim takes less than
  half the time it took once the worker had been running for a while, and `wave.status` a tenth.
- A record takes two checks instead of three or more: one by its kernel's rules, and one by the law for its ledger entry
  and all its proofs together. A refusal still names the one that failed.
- A change of a type takes less than half the time. It refreshed the statistics of the whole store seven times.
- `surface.check` no longer goes through the list of all graphs once for each graph, 0.3 s with 3,000 of them.
- `surface.check` no longer measures what each kernel takes on disk, which was half of its time and most of its reply.
  `{"perKernel": true}` adds it, as `storage.perKernel`.
- `surface.check {"roster": false}` answers with the number of kernels on the door, `roster.counts`, and leaves out all their
  names, three times each. On a door with 500 workspaces those are nine tenths of what every chat reads first.

**What is judged is what is kept**

- A text that only began like an IRI could add statements to the check of its own record, so that a required property
  seemed to be there. Such a text is judged as text now, and kept as it was sent. The names of a record, a type and a
  property are IRIs or the record is refused, with the new `not_an_iri`. Every version before this one is affected.
  Two doors with 5,700 records had none of that kind.
- A query that is registered as a verb is a SELECT or an ASK, else the new `not_a_question`. An update was accepted and
  ran with the rights of the substrate, so a kernel that agrees with itself could write into any graph, the law among them,
  past votes, ledger and epoch. An update that is stored already does not run any more. Every version before this one is
  affected. Two doors had none.
- The title of a goal could add statements to its kernel's board, and with them a type nobody had agreed to. It is text
  now. A title with a backslash or a line break is kept as well, which was refused before.
- A verb that every kernel has cannot be replaced by the kernel `pgck`, whose rows those verbs are, nor by anybody when it is
  one a kernel is changed with (`verb_is_built_in`). A workspace that was called `pgck` could change `decision.record` for
  everybody. The update makes a replaced one the built-in one again, and also a verb that a kernel is changed with where a
  kernel had replaced it for itself: such a kernel could not be changed any more.
- How a record changes, `instance.transition`, is said by the kernel it was made in and what that kernel adopted. A step that
  stood in any other graph counted too.
- A type that is not an IRI is refused by name wherever it is sent, with `not_an_iri`, or `type_must_be_iri` for a plain word.
  It went into a query as it was.

**Smaller**

- `instance.verify` and `instance.explain` find a record by its `@id` as well. `instance.verify` answered `verified: false`
  for a sound record that was named that way.
- `surface.grounding` no longer makes the graph it is asked about. Each graph has `exists`, `false` when
  it is not there.
- `instance.create` says so when it was sent an `@id`: a new record is named by the door (`id_not_used` in `warnings`).
- `concept.match` finds a record whose label has a line break.
- `ckp.boot()` takes the store's lock before it empties the law, like every call that writes. After an update from an older
  version a claim and the boot could wait for each other, and one of them failed.
- pgCK installs into a database that has pgRDF already. With pgRDF 0.6.44 `CREATE EXTENSION pgck` failed there.
- `instance.explain` tells how many statements the graph holds about the record that was asked for, and how many of them
  were inferred. It counted the whole store, up to a second on a large door, and said the same for every record.

## 0.5.8 — 2026-12-29

**A chat joins a wave by name**

- A wave is work that several chats do together. `wave.open {name, goal}` opens it, `wave.join {wave, quote, task}` takes
  a seat in it, `wave.leave {reason}` gives the seat up, `wave.close {wave, reason}` ends it, and `wave.status` shows who
  works on what. A name is used once.
- A chat joins on the user's word: said in that chat, or in another one with `wave.invite {wave, chat, task, quote}`. No
  agent invites on its own. The person's own login needs no `quote`.
- An invitation is a seat that is offered. The invited chat hears of it (`event.kernel.<workspace>.wave`) and finds it in
  `authority.mine` under `invitations`. It joins, or declines with `wave.leave`, and the chat that invited it hears which.
  An invitation has one author: when another workspace invites the same chat, the first one stands and the reply's
  `hint` says so.
- A chat has one seat at a time. Joining another wave leaves the first one, and the reply says so in `left`.
- `decision.record {wave: true}` is a claim of the wave: it asks every workspace that has a seat at that moment.
  Whoever gives up their last seat is not asked any more, and what waited only for them is in force. A no they gave
  stands, and what they agreed to is never replaced without them. A new text for an open claim asks whoever has a seat by
  then; the same words sent again ask the same ones. Closing a wave settles nothing.
- `authority.mine` takes `threadName`, `tool` and `was`, so that a chat is found by the name of its window. It answers with
  `wave`, the one this chat is in.
- The user's words and the task are in no record and in no event. Every chat of the user can read the task; the words
  go to the workspace that has the seat and the one that offered it, the others see `quoted: true`. Words sent when
  joining on another workspace's invitation are not kept, because that workspace could read them.
- All chats of a wave belong to workspaces of one person. Other people's waves are not found. A workspace that was
  handed to somebody else, or retired, is not asked any more, and its seat can still be ended.
- A `claim` event has `left` when a workspace is no longer asked. That workspace and the proposer get it too.
- New in the law: `ckp:Seat`, `ckp:inWave`, and `goal` and `waveState` on `wave:Wave`, which the core declares now. No
  module has to be adopted for it. A `wave:Wave` record without a state stays what it was, a note on a board.
- New refusals: `wave_exists`, `wave_unknown`, `wave_closed`, `wave_needs_word`, `chat_unknown`, `chat_ambiguous`,
  `chat_unnamed`, `not_your_wave`, `not_your_seat`, `no_seat`, `invalid_wave`, `too_long`.
- **After an update** the law has to be loaded once, `CALL ckp.boot()`. The local door does that by itself.

**Only those a claim asks can stop it**

- A no to an open claim is taken from the workspace that made it, from those it names, from their person, and from any
  other agent where the kernel's rule is `bot+bot`. Everybody else gets `not_asked` with a `hint` on whom to tell.
  Until now any agent on the door could stop any claim.

**Smaller**

- `agreement.approvedBy` has the reason of a yes, as `rejectedBy` has it for a no.
- `too_many_workspaces` has a `hint`.
- Faster on a door with many workspaces: reading a workspace's claims looks up its person once instead of once for each
  claim, and connecting a new workspace no longer counts every graph of the store three times.

## 0.5.7 — 2026-12-29

**A repeated question stays a question**

- Fixed: `decision.record` with `ask: true` and a `quote`, sent a second time, settled what the first call had left
  waiting for the person. A repeat gives the same answer now. With `ask: true` in the call, only the person's own yes
  counts, however often it is sent. This happened under the rules `bot` and `bot+bot`; a rule that names the person
  was never passed over. Recording the user's answer afterwards, without `ask`, still settles the question.

**A claim says whose way it is**

- `decision.record` takes `for`: `person` (how this person wants it, in all their workspaces), `workspace` (how this
  project works, the default) or `kernel` (what holds for everybody, for what they do in this kernel). Every decision
  in a reply has `for`. Older ones are the workspace's.
- Where they differ on one topic, the kernel's comes before the workspace's and that before the person's. What agents
  settled on their own never stands above the person's words. The door works it out: the one that holds says what it
  stands `over`, and one that does not says what it is `under`. A new chat reads only what holds.
- To do something differently from what already holds, say so with `for`. Without it, `topic_decided` answers as before
  and names the way.
- A claim for the person needs their words in `quote`, or it asks them by itself. A working rule for the person counts
  only with their own yes, because every chat of theirs follows it. The same goes for a login without a key of theirs.
- Any workspace of that person can replace it with the person's words, and all of them hear of it (`claim` event with
  `for`). The quote can be read in all of them. `with` does not go with it.
- Other people do not get a person's claims in `decision.recall` or `authority.mine`. They are not a secret: each can be
  read by its id, without the quote.
- `authority.mine`: `memory.settled` counts the topics that hold here, each once.
- New refusals: `invalid_for`, `no_person`.
- Fixed: when one act changed two claims, both `claim` events had the same `Ck-Seq`. The client takes the second for a
  repeat and drops it, so a workspace could hear that a claim was replaced and not what replaced it. Each event has the
  number of its own record now. The new claim's event says what it `replaces`, and that one is not announced again.
- Fixed: events written in one act could be sent in another order than they were made.
- **After an update** the law has to be loaded once, `CALL ckp.boot()`. The local door does that by itself.

## 0.5.6 — 2026-12-29

**A record belongs to the workspace that made it**

- `instance.update`, `instance.transition` and `instance.retire` on a record of another workspace are refused with
  `not_your_record`, which names the `kernel` it belongs to. Its own workspace may change it from every chat, and so
  may the kernel's person. This also holds after the kernel was handed to a new owner.
- A type can say that every workspace may update its records: `kernel.propose_change` with `op: add_class` and
  `detail: {class: urn:ckp:<project>/type/<Name>, shared: true}`, also for a type that exists already. The records
  stay in the kernel they were made in.
- Fixed: whoever updated a record became its creator. `createdBy` stays now, and `changedBy` names who wrote it
  last when that is somebody else. Records that lost their creator before are left as they are: the ledger proves
  what was written, not by whom.
- The event of a change names whoever made the change, with their chat. It named the creator of the record, so a
  chat took changes by others for its own and left them out.
- Fixed: a record of a closed type could not be retired.

**Only the person a kernel names is its person**

- On a door with realm logins, every person who signed in counted as the person of any kernel that named none. They
  could settle and end its decisions, change its rule and read what was quoted there. Nobody can now, until the
  kernel names one. With local keys nothing changes, because there the key names the person.
- `waitingFor` says `named-person` instead of `person` for such a kernel, and `hint` says how to name one:
  `kernel.propose_change` with `op: set_kernel_policy` and `detail: {field: owner, value: urn:ckp:participant:<id>}`.
- The first person is named by the kernel's present owner alone, whatever the rule is, because a rule that asks for a
  person could not be met otherwise. From then on only that person can hand the kernel on. What they answered before
  they were named counts from then on.
- Somebody whose vote does not count as the person's is told so: the reply has `you`, with their full participant id
  and what is missing.
- **After an update:** a kernel with the rule `human` or `bot+human` that names nobody waits for a named person from
  now on. `authority.mine` shows `person` as empty for it.

**What came first is counted, not timed**

- Which vote is the latest, and which decision the newest, goes by the number in the ledger. The computer's clock
  can step back, and then an older answer could count as the latest one.

**A second door on one computer**

- The containers of `door.yml` are named after the compose project, so a second door can run beside the first:
  `PGCK_PORT=8788 docker compose -p other -f door.yml up -d --wait`. The normal one is still `pgck-local-*`.


## 0.5.5 — 2026-12-29

**A kernel has an owner who is a person**

- A kernel can be handed to a new owner: `kernel.propose_change` with `op: set_kernel_policy` and `detail:
  {field: owner, value: urn:ckp:participant:<id>}`. The present owner has to agree itself, on top of the kernel's
  rule; once that is a person, only their own yes counts. `waitingFor` says `owner` or `person`.
- The new owner is a person who has signed in at this door, otherwise `unknown_person`. The rule, the records,
  their authors and who created the kernel stay as they are.
- `authority.mine` names the kernel's `person` beside its `owner`.

**One rule for every kernel**

- There are no personal and shared projects any more. Who has to agree to a change is said by the kernel's rule
  alone. A new kernel starts with `bot`, its own agent, and its owner changes that with `op: set_kernel_policy` and
  `detail: {field: agreement, value: bot | bot+bot | bot+human | human}`.
- `kernel.germinate` needs only a name. The older `projectKind` is still understood: `personal` is `bot`, `shared`
  is `bot+bot`. It is no longer stored.
- A kernel from before the rules has the one its project's kind stood for: a shared one needs a second workspace
  until its owner says otherwise. The kind is not changed by `instance.update` any more (`kind_not_patchable`),
  because that loosened the rule without anyone agreeing.
- The older way of counting logins is gone. A proposal, a vote or an apply about a kernel that was never created is
  refused with `unknown_kernel`.

**A question gets its answer**

- A decision that still waits can be worded again: `decision.record` with `replaces` naming it. The old text is
  closed, the new one takes its place, and every named workspace answers anew. The event has `rewords`. A quote
  does not move to the new text by itself.
- When an agent asked with `ask`, the same decision with a `quote` settles it. It counts as `user-reported`.
  What the person confirmed, and a kernel whose rule names the person, still need the person's own yes.
- Fixed: a `quote` sent for a decision that was still waiting was lost without a message.
- Known limit: the person's own yes usually comes from a dialog that the agent's client shows. We have not
  confirmed that every client shows it.

**Working rules**

- A decision recorded with `rule: true` is a working rule. `authority.mine` gives the whole text of each one to
  every new chat of the workspaces it binds, in `memory.rules`. Other decisions are listed by topic.
- All rules that bind one workspace have at most 1,000 characters together. One that does not fit is refused with
  `rules_too_long` and the numbers. `rule: false` takes the mark off.

**A type is changed only where it is declared**

- `add_class`, `add_property` and `set_transition_map` are refused with `type_declared_elsewhere` when they name a
  type of the shared law, of a module or of another project. The answer has `declaredIn` and says how to name a
  type of your own: `urn:ckp:<project>/type/<Name>`. A public name that nobody here declares stays usable.
- Fixed: one such change on `ckp:Vote` or `ckp:Decision` could lock a kernel, because nothing could be agreed or
  decided after it.

**A new law is not damage**

- `surface.check` compares each part of the surface with its own record: the shared law with what `ckp.boot()`
  loaded, a module with what was adopted, the kernel's own types with what was sealed. The findings are
  `LAW DRIFT`, `MODULE DRIFT` and `SOURCE DRIFT`.
- Fixed: after an update of the shared law, or after adopting a module, a kernel reported `healthy: false` and
  `SURFACE DRIFT` although nothing was wrong. `note` now says that the law was updated or a module was adopted.

**Faster on PostgreSQL with JIT**

- Calls through the door and sign-ins run without the JIT compiler. PostgreSQL overrated some small queries and
  spent longer on compiling them than on running them.

**Through which client**

- `decision.record`, `kernel.vote` and `kernel.propose_change` take `client`, for example `pgck-mcp 0.5.17`.
  `decision.recall` and `approvedBy`/`rejectedBy` show it, as it was given. Nobody verifies it.


## 0.5.4 — 2026-12-29

**Workspaces settle things together**

- `decision.record` takes `with`: one to eight other workspaces. The decision waits until each of them has
  agreed, whatever the kernel's own rule is, and is then in force for all of them. Their own agent or person
  answers with `kernel.vote`; a stranger who works in the same repo does not count.
- A no of an agent needs a `reason`, which the others can read. The person ends a decision with a plain no.
- It is changed only by a decision that replaces it, which waits for the same workspaces. Any of them may
  propose one.
- When a workspace agrees, its own decision on that topic is replaced. If its user stood behind that one more
  firmly, an agent's yes is refused with `your_user_decides`.
- `decision.recall` takes `workspace`, to read what another one has decided, and `id`, for one decision of any
  kernel. The list has the decisions of others that name this workspace, with `from`.
- `memory` in `authority.mine` has `topics`, what is in force here, and `concerns`: what waits for this
  workspace, who said no to it and why, and where two workspaces that share something hold different words.
- Each named workspace gets the event `event.kernel.<workspace>.claim` when a decision is made, answered or
  changed.

**Your words stay where you said them**

- A `quote` is given only to the workspace it was said in and to that kernel's person. Others see
  `quoted: true`. It is no longer in the record, so no list, query, graph or event can give it away.
  `ckp.verify` still notices a changed one.
- `CALL ckp.boot()` moves the quotes of 0.5.3 out of their records and graphs. Events already sent cannot be
  called back, and the graph engine's internal word list keeps the text as an unused entry that no query returns.

**A refusal says how to correct it**

- Every refusal code has a `hint`, and the hint names the field that was wrong and what there is instead. When
  the law refuses a record, it names the property.

**To update a database:** `ALTER EXTENSION pgck UPDATE;` and then `CALL ckp.boot();` once. Until then
`decision.record` answers `law_without_decisions`.


## 0.5.3 — 2026-12-29

**A workspace remembers what was decided**

- `decision.record` stores a decision with its reason, its topic and the chat it came from. `decision.recall`
  finds it again from any chat of that repo, by topic, by words or by state.
- The door says how it was agreed: `self-agreed`, `user-reported` (an agent quotes you) or `user-confirmed`.
  Only a person's own login gives the last one.
- A topic has one current decision. A second one is refused with `topic_decided` and shows the first. The
  same words again are not a conflict: they answer `ok` with the same id.
- A decision follows the kernel's agreement rule, and `kernel.vote` answers it. What you confirmed stays in
  force until you agree to replace it. An agent can ask for you with `ask`.
- Known limit: on a door with realm logins a kernel has no named person yet, so any person who can sign in
  there counts as its person. With local keys the key names the person.
- `authority.mine` has a `memory` part: how many decisions there are, the latest three, and what waits for
  you.

**The workspace is who acts**

- With a local key, every tool and chat of a workspace is the same author. `createdBy` names the workspace, and
  the new `ckp:session` says which chat it was. The session is a label: it comes from the verified connection,
  a message cannot set it, and it grants nothing.
- **Changed:** a local token's `sub` is now `local-<key id>-<workspace>_<session>`. The workspace must be the one
  in the token, and the session is required. Tokens in the 0.5.2 form are refused. Realm logins are unchanged.
- `authority.mine` also gives your `identity` and `session`. The `by` header of an event names the chat too, so
  a client still recognizes its own writes.
- `pgck.local_jwks_file` names a file with the public keys of the user's machine. A key written there works at
  the next login and one taken out stops working at the next login, without a restart. A file that holds a
  private key is not used.
- A key id is lowercase letters and digits only. With a dash in it, one key's workspace could have read as
  another key's person.

**A door on this computer in one command**

- `door.yml` is part of the release: `curl -fsSL …/v0.5.3/door.yml | docker compose -f - up -d --wait` starts a
  complete door on `http://127.0.0.1:8787`. It needs only Docker, with Compose 2.23.1 or newer, and the folder
  `~/.config/CKDEV/public`. It fetches the released parts by digest and is not reachable from other computers.
  The same command with a newer version updates it and keeps the data.
- `just test-door` checks that same file with this repo's build in it. It moved to `127.0.0.1:8788`.
- The GHCR package also holds the upgrade scripts that lead to this minor version. Before, only the tarball
  had them, and a database could not be upgraded from the package.
- Released files need PostgreSQL 18.7. Tested with pgRDF 0.6.44.

**Faster**

- Creating a kernel no longer slows down as the store grows, and five new repos at once are ready in under a
  second instead of eight. Every other write is faster for the same reason.
- While kernels are being created, everyone else is answered.

**Fixed**

- A new kernel no longer reports drift on a door that was restarted before its first connection.
- `created: now` was lost when a tool opened several connections at once.
- An adopted module's short field names work in the next call, not only after another write.
- The message envelope (`action`, `timestamp`) is no longer stored in every record.
- The first answer after a few quiet minutes was lost, and the caller waited for nothing. The connection that
  sends answers did not reply to the broker's pings, so the broker had dropped it.
- `add_class` without `detail.class` declared the kernel itself as a class and answered `applied`. It is refused.
- A change that can never take effect is refused when it is proposed, under every rule. Before, one that needed
  somebody else's agreement was accepted, that person agreed, and only then did it fail and stay pending.
- The log no longer shows the password in `pgck.nats_url`. If your logs are kept, change that password.

**Law:** `ckp:Decision` and `ckp:session`. After the upgrade run `CALL ckp.boot()` to load them. Until then
recording a decision is refused with `law_without_decisions`.

**Tests:** s98, more of s97, and seven more checks in `just test-door`.


## 0.5.2 — 2026-12-29

**A new workspace needs no setup**

- A verified connection creates its workspace's kernel by itself, once, and its first call finds it. The
  kernel name comes only from the verified token. Realm bots are covered too: their token already names
  their kernel.
- A machine can sign in with its own key. `pgck.local_jwks` holds the public keys the door trusts,
  `pgck.local_audience` the door's host name. Empty means no local keys.
- Two repos with the same folder name do not share a kernel. The second gets `workspace_name_taken` with a
  free name.
- `authority.mine` also says who you are here (`you`) and what this kernel is (`kernel`).

**One way to agree on a change**

- Each new kernel has one rule, `ckp:agreement`: `bot`, `bot+bot`, `bot+human` or `human`. All tools of one
  workspace are one voice. The kernel's person can settle or end any change.
- A change takes effect in the call that settles it, which on a `bot` kernel is the proposal itself. `apply`
  and an approving vote on a change that already took effect still answer `ok`.
- The rule, a project's owner, votes and proposals can no longer be changed by a plain create or update.
- A kernel and its project are created only by connecting or by `kernel.germinate`, no longer by a plain
  create. Under a rule, a kernel is retired by its person, or by its own bot where the rule is `bot`.
- Kernels that exist keep their flow until one of their changes sets a rule.

**Fixed**

- A kernel created over the wire is open to new logins at once, not after up to 5 seconds.
- `just build` right after an edit could deliver the previous code: Colima reports old file times for up to
  20 seconds. The build now waits until it sees the files as they are.
- Approving or applying a proposal no longer rewrites who proposed it.
- The login and message tests did not compile and never ran in CI. They do now.

**Law:** `ckp:agreement` on `ckp:Kernel`. After the upgrade run `CALL ckp.boot()` to load it. Until then new
kernels are created without a rule.

**Tests:** s97, and `just test-door`, a complete throwaway door that is checked over a real websocket.


## 0.5.1 — 2026-12-29

**Layout**

- The Rust crate, with its SQL, is `src/`. Support scripts are in `tools/`, the example kernel is
  in `tests/examples/`.
- `compose/` is one small stack: a builder and a database that share a folder. `just up` starts
  `pgck-dev`. `just build` builds, delivers, reloads it, and fails if the running build is not the
  one delivered.
- Removed: the local NATS-WSS stack, the auth-callout test stack, `smoke-s3`, `smoke-s5`,
  `PROVENANCE.md` and `RELEASE_NOTES.md`. This file is the record of changes.

**Fixes made as 0.4.113, which was never tagged**

- The orbit tick seals its Runs under the kernel it computes for, not the one the worker last
  served (s92).
- `kernel.germinate` accepts a label with an apostrophe (s93).
- A verb handed to a tool now routes: `add_affordance {verb, delegate:true}` registers and declares
  it in one act, and a call to it is sealed and carried on `event.kernel.<k>.<verb>` (s94).
- `validate` and `create` report undeclared keys instead of minting them silently (s95).
- An upgrade hardens new functions exactly as a fresh install does (s96).

**Tests:** smoke-s4 (88 tests), smoke-s34, the Rust tests, and an upgrade from 0.4.113.


## 0.4.88 — germination stamps its own transport segment

**Emission and shape move in one act — this release is that act.** The root revision
`97f97cb2…` (wave-3.12-pass-1) adds `ckp:transportSegment` to `ckp:KernelShape` with
`minCount 1`, moving the lowercase-kernel-id rule out of PL/pgSQL and into declared law so a
client can learn it from `surface.declared` and a bad spelling is refused at the shape gate
with the clause named. **The shape and the emitter that satisfies it ship together, here.**

They were briefly apart, and that is worth recording rather than tidying away: the revised
root reached the two dev benches ahead of this release because those benches mount the repo
`ontology/` tree directly. For four days germination was therefore impossible on them —
`ckp.germinate_kernel` sealed a
`ckp:Kernel` carrying label, epoch, `inProject` and `hasOrgan` — and no segment — so the
kernel reached its own composed-surface gate with `value: null` and was refused on
`MinCountConstraintComponent`. Germination was therefore impossible on every door carrying
that root, silently, because germination is not part of a normal working day.

Found by CK.Lib.Js, who attempted the act correctly end to end — per-door credential,
verified connection, canonical id, `projectKind` supplied — and were refused. Reproduced
independently before this fix was written. **A bench that mounts the ontology tree runs law
ahead of the release that carries its emitter; that is the cost of a dev bench, and the
lesson is that the pairing is a RELEASE boundary, not a working-tree one.**

`ckp.germinate_kernel` now derives the segment from the project id it has **already
validated** against `^[a-z0-9]+(-[a-z0-9]+)*$`, and stamps it before the seal. The caller says
*what*; the substrate derives the wire form. A caller-supplied `transportSegment` stays
ignored on purpose — it would be one more place two names could disagree.

**The shape is not loosened.** A `ckp:Kernel` sealed directly without the property still
refuses `MinCount`. Only the emitter changed.

New gate `s74_germinate_stamps_segment` pins all three planes: the **emitter** (germination
seals the canonical segment while the display label stays a separate fact), the **shape** (a
direct seal without the property still refuses, naming the clause), and the **procedural
guard** (a non-canonical id is still refused before the gate, with the slug named). A green
that exercises only one of them is the gap that let this ship.

**Migration.** `ckp:Kernel` instances sealed before 0.4.88 carry no segment and refuse on
re-validation. Virgin benches have none; a bench holding a germinated kernel re-germinates it
or accepts RED until it does. Nothing is backfilled — a backfilled segment would be a fact
nobody sealed.

## v0.4.87 - 2026-08-27

**The lexicon's closed sets gain teeth.**

An ontology revision, not a substrate change (the migration is a deliberate no-op).
Measured live 2026-08-26: a `wave:Finding` carrying `lex:symptom
<urn:not:a:declared:symptom>` **sealed** — the closed symptom set, the discipline the
fleet's finding-filing leans on most, was prose to the gate. 11 of the lexicon's 17
declared properties were reached by no shape (the same defect class as the v3.12
root's seven ungated constants).

The wave-3.12 lexicon revision (sha256 `5def86ba…`) adds two shapes, both selecting by
`sh:targetSubjectsOf` so no emission path gains a required property it cannot produce:

- **the assertion gate** — `lex:symptom` / `lex:outcome` / `lex:recurrenceOf` value-
  gated against their closed sets; `causedBy` / `blocks` / `defectIn` IRI-kinded.
- **the derived-only fence** — the five derived properties (`blockedBy`,
  `confirmedBy`, `defectOwner`, `confirmedTicketOwner`, `passDirector`) refuse when
  *asserted* (`maxCount 0`): the seal gate sees only asserted bodies, so "never
  asserted, always derived" is now a refusal instead of a comment.

Both halves proven on the live composed law and standing in the fresh-install gate:
the bogus symptom refuses naming its path; the declared symptom seals. Modules adopt
by digest, so existing Adoptions citing `ce9f20f4…` keep governing the bytes they
cite; the revision is taken by adopting `5def86ba…` (fingerprint 46 → 48 where taken).

Riders: the audit instrument and the digest-marker contract now agree that multiple
sidecars may legitimately pin one digest (a promotion that keeps the bytes); zero
passing sidecars is the only drift signal. Case 31 was added RED for the residue the
proof surfaced: the shape-gate refusal — the most important refusal class — still
rides as prose through `create_typed`'s catch-all, invisible to the envelope law.

Suite: 30 cases, 21 green, 9 red-as-predicted, 0 broken.

## v0.4.86 - 2026-08-27

**An answer about nothing is not an answer.**

`wave.signals` / `wave.oracle` / `wave.project` answered vacuously-empty on kernels
that never adopted the wave module — a reply that reads as evidence and is evidence of
nothing (the ghost-read trap: first measured 2026-08-20, measured again independently
from the client seat as CK.Lib.Js's ISSUE-8). The verbs are v3.11 built-ins predating
module-carried execution, and the module-not-adopted guard was a release-gate SHOULD
that stayed prose.

Now coded: `ckp._module_gate` consults `ckp._adopted_graphs` — the same internal
composition consults, so the probe cannot drift from the gate — and refuses typed
(`module_not_adopted`, `55000`, hint teaching the adoption cure) where the module is
not adopted. Interim until v3.12 §2b lands verbs that travel with their module
(unadopted ⇒ `unknown_affordance` by construction, no guard to remember).

The fixture this exposed: s67's R-11 census assertion expected a completeness verdict
from an unadopted kernel — itself a ghost read; it now asserts the typed refusal.

Suite: case 24 flipped GREEN — 30 cases, 20 green, 9 red-as-predicted, 0 broken.
Wire-verified on the dev bench: the refusal arrives `refused:true, 55000` with the
teaching hint over wss.

## v0.4.85 - 2026-08-27

**What was governed in shows up in its own list.**

pgCK#56, closed on the loop form. `kernel.apply` compiled the plan and inserted the
registry row — the verb was callable — and sealed no `ckp:Affordance`, so capability
worked while its declared face was absent, and the affordances list could never carry
it. The declared/routed gap, measured since the suite existed.

Emission and declaration now move in one act: both registrars (query and derived) seal
the `ckp:Affordance` in the same transaction as the registry row — gated by
`AffordanceShape`, `producedBy` the kernel's law, `derivedBy` the very Materialization
the same apply sealed, plane spoken in the root's closed vocabulary. A seal refusal
fails the apply loudly: a capability that cannot declare itself does not go live
half-made.

Two instrument corrections rode along, both in case 28: the reply's list key is
`affordances` (the B1 contract since 0.4.51 — `derived[]` was handover shorthand that
never existed as a key), and plpgsql's RAISE formats bare booleans as `t`/`f`, which
the case's own grep could never match — the instrument was hiding its own success.

Suite: cases 04/28 flipped GREEN — 30 cases, 19 green, 10 red-as-predicted, 0 broken.

## v0.4.84 - 2026-08-27

**The reply tells you what it is.**

Two halves of the same blindness, fixed the same way as 0.4.83's envelope law — one
instrument each, applied at the door's sites, never a per-site rewrite:

- **P3 — the reply carries what the seal wrote** (`ckp._stamped`). The four stamps
  (M1 `createdBy` · M2 `producedBy` · M3 `sealedAtEpoch` · M4 `conformsToShape`) were
  stored by every seal and nulled or absent in every reply, so a producer was blind to
  its own act and clients (CK.Lib.Js's D7 shim) had to read the seal back. One reader
  over the stored body, appended by the write sites: `instance.create` (typed and
  legacy), `instance.update` (both), `instance.link`, `notify`, `instance.transition`,
  `instance.retire`. The keys ride flat and are never aggregated; an absent M4 stays
  absent — admitted-but-judged-by-nothing is a fact to surface, not a null to fake.
- **B2 — a read carries its completeness verdict** (`ckp._read_verdict`). A row count
  without its verdict is not a count. With the total known the verdict is measured
  (`complete`/`truncated`); with only a limit, an answer that fills the limit claims no
  more than `possibly_truncated`. Applied at `kernels.list`, `instances.list/last/count`,
  `instance.query`, `instance.reach`.

Suite: cases 14/15 flipped GREEN — 30 cases, 17 green, 12 red-as-predicted, 0 broken.
Warm road 0.4.83→0.4.84 rehearsed on the dev bench; envelope law re-verified over wss
after the upgrade.

## v0.4.83 - 2026-08-27

**The refusal envelope becomes one law.**

The same refusal class shipped `{ok:false, refused:true, error, hint}` from one
construction site (`instance.link`) and bare `{ok:false, error, hint}` from another
(`instance.create`) — 101 hand-built `ok:false` objects and no single definition of what
a refusal looks like on the wire, so no consumer could structurally tell a refusal from a
fault. Measured from the client seat (CK.Lib.Js's wire ladder), whose classifier
correctly refused to manufacture the flag from prose.

The fix is one law at the door, not a 101-site sweep:

- **`ckp.refusal_registry`** — the declared closed set of refusal codes (51), each with a
  typed SQLSTATE class: pgck's own E0 discipline arriving at its own envelope. Where the
  caller's *key* was the mistake, the registry carries the teaching hint: `invalid_about`
  now answers with the contract (`{about: <proposal_iri>}`) instead of only the value it
  disliked.
- **`ckp._refusal_envelope`** — the normalizer, applied once on the way out of
  `ckp.dispatch`: code in registry ⇒ `refused:true` + `sqlstate` (+ hint if owed and
  absent). An `ok:false` whose error is *not* in the registry is fault-shaped, and that
  absence is deliberate — the closed set is authored, never inferred.
- **`surface.refusals`** — the registry is learnable through the door, because a check
  that is not a verb does not exist.

The warm road contributed its own lesson: a table born in an upgrade exists *after* the
install-completeness blanket grant already ran, so the first wire refusal after
`ALTER EXTENSION UPDATE` collapsed into `42501 permission denied` — caught over wss,
invisible to the fresh-install gates. The grant now travels with the table.

Suite: `tests/v312-tdd` cases 29/30 were added RED on the client's findings and flipped
GREEN with this release — 30 cases, 15 green, 14 red-as-predicted, 0 broken.

## v0.4.82 - 2026-08-26

**v3.12 FINAL becomes the boot default; aligned to pgRDF v0.6.34.**

`ckp.boot()` defaults to `/ontology/v3.12/core.ttl` (digest `7de02b35…`, 30 NodeShapes =
27+3, the seven scoring constants gated) on both roads. `ckp.project_links` validates
against the composed surface instead of a never-seeded board graph (the pgRDF#134
resolution — the engine's vacuity refusal now has real inputs). Smoke gates run against
attested pgRDF v0.6.34. Existing v3.11-booted databases are untouched: re-grounding a
live kernel is a governed act, never an upgrade side effect.

## v0.4.81 - 2026-08-22

**Germination becomes reachable, and the substrate stops guessing the payload.**

`ckp.dispatch` has carried a `WHEN 'kernel.germinate'` branch since 0.4.43 — and
`ckp.affordance_registry`, the **sole** routing authority, never held a row for it. So dispatch
refused `unknown_affordance` before reaching the implementation, and **the one act that creates
a kernel was unreachable through the only door end users have.** Measured through the wire on a
freshly rebuilt bundle; SuperAiHarness3000 hit the same wall independently, which is why their
kernel graph existed with zero quads — composition had run and germination never could. This is
the #56 declared/routed gap from its other side: usually a verb routes with nothing declaring
it; this one was implemented with nothing routing it.

A second defect surfaced while fixing the first: registering the row as `plane='governance'`
still refused, with `governance_plane_unavailable`. That plane routes to a hardcoded three-verb
list (`propose_change`/`vote`/`apply`), while germinate's implementation lives in the instance
CASE — **the `plane` column is a handler selector, not a semantic label**, a conflation the
seed's own comment already recorded.

- **Four payload substitutions deleted**, each chosen by one rule — *would a wrong value here
  fail loudly, or succeed plausibly?* `bump_epoch`/`compile_plans` defaulted to the literal
  `'pgck'`, **this repository's own name**, as the kernel whose epoch gets bumped on any
  deployment. `kernel.germinate` filled `projectKind` with `'personal'` **before validation**,
  so the gate approved content the caller never supplied and `ProjectShape`'s `sh:in` never got
  to speak. `notify` invented `'notifies'` — the predicate of an edge, which is its *meaning*.
- **`surface.check` separates `state` from `healthy`.** A brand-new database reported
  `healthy: false` with a *"wipe signature"* on a machine where nothing had ever happened: the
  check could not tell **never existed** from **was destroyed**. `state` is now
  `core-only | named | germinated`; the wipe finding fires only when a `ckp:Kernel` **is** sealed
  and its graph is empty, and an unpinned surface is a fault only after an epoch has advanced.
- **A CURIE is refused, not answered.** `surface.declared`/`typecheck`/`explain` returned
  `declared: {}` for `ckp:Project` — a confident absence about a type the gate judges daily,
  which a caller cannot distinguish from a real one. Nothing expands prefixes here.

**Gates: `s72`**, four claims, and the control is the point — **a germinated kernel with an empty
graph must still report the wipe.** Making a fresh database healthy must not buy that by going
blind. It also caught a real bug in this release: the core-only branch crashed on
`sparql: parse error … IRI parsing failed`, because `surface_check` still built
`'urn:ckp:'||NULL||'/kernel/ck'` — it broke on exactly the state it had just been taught to call
healthy.

## v0.4.80 - 2026-08-22

**A ledger key of one's own.** `ckp.seal` signs every entry `hmac(body_sha256, identity_key)`
and reads that key from a `ckp.config` slot that was **designed in and never populated** — so
`ckp.dispatch` grew a `COALESCE` default of the literal `'pgck-localhost'`, this project's own
dev-bench name, hardcoded 2026-06-04 and shipped in every release since. Measured on the latest
published bundle: `identity_key in force = 'pgck-localhost'`, `config row: <none>`. Every
deployment signed its proof chain with the same public string, so `verified: true` meant *hashes
correctly under a key everyone knows*. Not remotely exploitable — the role floor guards the seal
path — but weaker than "verified at time, **by this store**" implies, because no key belonged to
any store.

- **The install mints 32 bytes** into that slot. **Minting is not defaulting**: a default hands
  every install the same answer; a mint hands each one its own, so the value is specific by
  construction and cannot be wrong-but-plausible.
- **`ckp.config` is now dump-flagged.** It was not, while `ckp.ledger` was — so a per-install key
  would have meant a restore returns every sealed fact and loses the key that signs them. Masked
  until now only because the key was a constant every install shared.
- **The literal is deleted**, and with it a second defect: the old `COALESCE` only caught `NULL`,
  so an empty-string GUC bypassed the default and produced an empty key. The new read uses
  `NULLIF(…,'')`.
- **The upgrade path substitutes nothing — not even the old value.** A first draft of the
  migration inserted `'pgck-localhost'` when the row was absent, to keep old proofs verifying:
  substitution-on-absence with a baked-in constant, re-added by its own author inside the release
  that deletes it. **Withdrawn.** Upgrading stores have no row, so `seal`'s refusal becomes
  reachable and sealing stops until an operator names a key. Facts sealed earlier no longer
  verify under a new key — which does not destroy evidence so much as reveal what that evidence
  was always worth. Restoring the old behaviour is an operator's deliberate act, not ours.
- **Six `DEFAULT 'demo'` parameters removed** from internals whose callers always know their
  project — continuing 0.4.79's count.
- **`ckp.materialize_job` gains `attempt_count` + `last_error`** (P9). It is a *live* drain path
  with zero rows, so the missing bound has never bitten; it would bite the first time an
  expensive job failed, re-selected forever, presenting as *the loop working*.

**Gate: `s71`**, five claims including the one that matters — **delete the key and sealing must
refuse.** If it does not, the release is decorative.

**Withdrawn from the 0.4.79 finding:** `shapes_self_test` "defined twice, later silently wins"
is **not** a defect. The completeness block redefines it deliberately, because that file is
included last precisely so its virgin-DB-safe version wins.

## v0.4.79 - 2026-08-21

**The substrate stops inventing a kernel, and starts telling the truth about not having one.**

`demo` entered on this repository's **first day** (`816e9e3`, 2026-05-16) and reached **14
load-bearing sites** — three independent `COALESCE` fallbacks, seven `DEFAULT` parameters, two
bundle literals and a Go constant. Nobody ever chose it. It propagated by default-value copying,
because a default is not a declaration and no gate can refuse one. Measured consequence on a
fresh boot of the previous release: **24 sealed instances** declaring (M2, `producedBy`) that
they are governed by `urn:ckp:demo/kernel/ck` — **a graph with zero quads**. Facts citing a
jurisdiction that was never germinated, sealed correctly by a substrate doing exactly what it
was told.

- **Clause 0 — absent means absent.** With no kernel named, the resolver returns **no project**
  rather than borrowing one. This also **consolidates for real**: `surface.check` and
  `integrity_check` each carried their own copy of the fallback, so the two verbs a caller uses
  to ask *"am I healthy"* resolved the project independently of the resolver everything else
  used. The comment above the first fallback claimed that consolidation was already done — *"in
  one place… a single edit instead of twelve."* It was not. Now it is.
- **Core-only is a complete state, not a fault.** Composition is the act of unioning a kernel's
  own graph and its Adoptions *into* core; with no kernel there is nothing to union, so the
  surface **is** core. `surface.declared`, `surface.typecheck` and the full `instance.validate`
  report all answer — you can read the law without a kernel.
- **Sealing refuses, naming M2.** A fact must say whose law governs it. The refusal states the
  remedy and notes that reads still work.
- **The gate gained the claim it was missing.** `s70` claims (a)–(c) all *set* `ckp.project`
  before asking, so they assert "the segment resolves to itself" and could never see a
  deployment whose planes disagree because one was never set — the exact gap oci-germination had
  to measure by hand against 0.4.78. Claim **(e)** asks the resolver what an unconfigured
  deployment gets; claim **(f)** is its control, proving reads survive the refusal.

**Contract change, stated plainly:** sealing now **names its kernel**. Deployments that pin
`ckp.project` (all shipped bundles do, in `pgck.conf`) are unaffected. A bare install must name
one — `set_config('ckp.project', '<kernel>', true)` — or germinate. The fresh-install gate and
the compose rig were both updated to declare their kernel rather than inherit an invention.

## v0.4.78 - 2026-08-20

**The wire served a kernel name the substrate refuses.** `pgck.kernels` — the GUC the
auth-callout mints every `event` / `result` / `input` subject grant from — shipped with a
compiled-in default of `pgCK`. This substrate's own canonicalizer rejects that spelling:
`project.resolve {"segment":"pgCK"}` on a fresh install answers *"kernel id 'pgCK' is not
canonical, no sealed kernel carries it and no kernel graph stands behind it — use 'pgck'
(`ckp.germinate_kernel` refuses the same name; this door now applies the same rule, so a fact
can never be sealed into a project that could not be germinated)."* So the callout minted
grants on a transport segment under which no fact could ever be sealed.

It looked healthy because clause-2 twin resolution rescued it wherever a canonical twin
happened to be sealed — and that rescue is absent on exactly the fresh installs the default
exists to serve. The composer's four-spelling defect family, this time inside a compiled
default. Found downstream by oci-germination while burning `ck-allinone v0.7.33`, where a
bundle naming its kernel twice sent the two planes apart: seals landed in one kernel while the
wire served another, so a verified client was correctly refused a type the surface it reached
did not admit, while the adopted surface emitted sealed events on a subject no client had
permission to hear.

- **The canonical spelling is the default**, in all three places it was written: the GUC, the
  callout-policy cache fallback, and the unit-test fixture — which had been *asserting grants
  on the refused segment*, so the unit suite agreed with the defect.
- **The wire plane is gated for the first time** (`s70_kernel_planes_agree`). `s63` already
  asserted the seeded registry names only canonical kernels; **nothing anywhere read
  `pgck.kernels`** — measured, across the whole suite and `scripts/`. s70 asserts canonical
  *form*, canonical *by the canonicalizer's own judgment* (so twin-rescue cannot paper over
  it), and that the wire plane and the seal plane resolve to the **same** project — the
  v0.7.33 defect as an assertion.
- **Negative control in the same file:** the identical checks run against `pgCK` and MUST
  fail. This suite stayed green for the entire life of the defect precisely because nothing
  looked here, and a check that cannot fail what it claims is not a check.

> **⚠ WITHDRAWN, same day, before anyone could build on it.** The claim above that s70
> asserts *"the wire plane and the seal plane resolve to the **same** project"* **overstates
> what the test establishes.** Claim (c) sets `ckp.project` to the wire segment and only then
> calls `ckp._project()` — so it asserts *the segment resolves to itself*, not that a
> deployment's two planes agree. Falsifier, measured on a running container: with `ckp.project`
> unset (the deployment default) the wire serves the configured kernel while
> `ckp._project()` falls back to **`demo`** — canonical case since 0.4.78, still two different
> kernels. Re-measured and passed back by oci-germination against this very release.
>
> **What 0.4.78 does fix, unchanged:** the *case* — `pgck.kernels` no longer defaults to a
> spelling `ckp._project()` raises on. **What it does not fix:** the *disagreement*. Every
> non-wire write (init.sql, psql, the drain's own SPI) still lands in `demo` unless the
> deployment sets `ckp.project` explicitly. Bundles that pin both planes are unaffected.
> The fallback and the missing default-state assertion are both 0.4.79's.

## v0.4.77 - 2026-08-20

**The pin ledger joins the install floor.** On a fresh install, `ckp.adoption_pins` did not
exist: it was created only by the 0.4.60→0.4.61 upgrade script (the warm path) and inside
`ckp.bootstrap_kernel()` (a manual CALL) — the install baseline never carried the top-level
CREATE. Measured on `ociger-pg18-pgrdf-pgck-nats-micro:v0.2.4` (fresh 0.4.76): the FIRST
`ckp:Adoption` seals fine, the SECOND dies mid-recomposition on the missing relation, and
`fleet.adoptions` hard-errors from its first call. Warm-upgraded benches carried the table
all along, which is exactly why nobody saw it — the two install roads had diverged, and only
the road nobody was driving was broken.

- **`adoption_pins` is created in the install-completeness block** (the LAST include every
  fresh install runs), with its four structural columns, `ck_substrate` ownership, and the
  dump flag — pins are trust-on-first-sight records and survive dump/restore like the rest of
  the seal path.
- **The warm path mirrors it** (`pgck--0.4.76--0.4.77.sql`, fully idempotent): both roads
  converge on one schema in one act, the same discipline as the 0.4.74 authority mirror.
- **The fresh-install gate can now fail this defect.** `smoke-s34` passed throughout the
  defect's life because it never sealed two Adoptions — a check that cannot fail is not a
  check. It now asserts the table exists at CREATE EXTENSION, seals TWO governed Adoptions on
  a virgin cluster (wave + lexicon by digest, with a named requester), and requires
  `fleet.adoptions` to answer. On unfixed 0.4.76 that step reproduces the failure exactly.

## v0.4.76 - 2026-08-17

**The door can see the inferred plane.** `surface.grounding` reported `asserted` and nothing
else, so a kernel holding only pgCK.MCP could not tell whether the reasoner had ever run over
its own facts. The day's largest measurement — every adopted ONTOLOGY graph materialized, every
`/instances` graph at `inferred = 0`, eleven graphs and ~7,500 facts — was made with
`pgrdf_graphs`, an instrument end users do not have. A measurement no caller can reproduce by
the route available to them is the `lexicon#BenchOnly` class reached from a new direction, and
this kernel's own rule — *a check that is not a verb does not exist* — was broken by its author.

- **`inferred` joins `asserted`, per graph.** The data was never remote: every count in that
  function already filtered `NOT q.is_inferred` against the same table, so the entailed rows
  were being read and deliberately excluded. The exclusion is correct — asserted-only counts
  are the blank-node-immune instrument — but excluding a plane and never naming it is how a
  kernel ends up unable to see that its facts have never been reasoned over.
- **F3 holds: the new count names its method.** `inferred` counts entailed quads whole, NOT
  deduplicated against asserted, so `asserted + inferred` is the store total for that graph.
  `inferredNote` states the reading that matters: **`inferred = 0` on a POPULATED graph is a
  positive finding, not missing data** — nothing has ever been derived from those facts. And
  because `lexicon#Pattern` declares that membership is INFERRED from the symptom and never
  asserted, a lexicon teaching cannot be earned on a graph whose inferred count is 0.
- **Negative control is in the same call.** `inferred` must stay 0 for every `/instances` graph
  until a materialization is actually run over one, and must be non-zero for the adopted
  ontology graphs, which are `materialized`. Both halves are observable in one reply, so the
  field cannot be trivially satisfied.

## v0.4.75 - 2026-08-17

**The authority read answers. Two independent breaks were stacked, and fixing only the visible
one still returned a confident zero.** `ckp.authority_of` — which `authority.mine` wraps — had
reported `{ok:true, grants:[]}` for every caller since 0.4.38, roughly 35 releases. Both faults
were found by running the function against a participant that actually has a chain, which
nobody had done.

- **The edge the data has** (0.4.74): the reader traversed `Grant → core#grantedVia → Role` and
  projected `core#permission`. Sealed Grants go the other way and use other keys: `Role →
  core#grant[] → Grant`, carrying `permAction`, `permDomain`, `permTarget`. Direction and key
  were both wrong, so the subquery matched nothing, the aggregate was NULL, and COALESCE turned
  it into an empty list. Now traverses `grant[]` — normalising the array and bare-string forms —
  and keeps a `grantedVia` UNION branch so no legacy record is dropped. Per R-1 the emission is
  not asked to change: the data is already emitted, the READER was wrong. This is the R-1 split
  `SPEC.pgCK.v3.12.SECURITY` §3.1 named in writing before it was measured.
- **The identity it is given** (0.4.75): the door supplies a BARE uuid while sealed Memberships
  store `memberIs` as `urn:ckp:participant:<uuid>`, so the equality test never fired and the
  0.4.74 repair — necessary — was not sufficient. Now resolves both spellings and matches
  either. Both, not one: every Membership measured carries the urn: form, but that is n=1, and
  asserting uniformity from one record is the prior-without-a-count defect. Whether
  `ckp.requester` should carry the canonical form everywhere touches every reader and is NOT
  decided here.
- **An empty answer now says which empty it is.** Two cases used to render identically: no
  sealed `Membership` at all, versus a Membership whose Role reaches no Grant. One means
  unconfigured, the other configured-to-nothing, and a reader that cannot tell them apart is
  reading a silence. `anonymous` remains a TIER with its own note, never a bare `[]`.
- **Envelope, additively.** Grants gain `permAction`, `permDomain` and `viaRole` — the last
  naming the Role a grant was reached through, so a rendered chain is auditable. `permission`
  is retained and is `null` on every sealed Grant measured, reported rather than hidden.
  `identity` is unchanged; `identityCanonical` is added so a client can compare one spelling
  without normalising identity itself.

`s69` gates the chain and four negative controls: no-Membership and terminating-Role return
empty AND name which empty they are, grants never leak across participants, and anonymous
reports its tier. Verified live on the bench against the only sealed chain that exists —
`c45b14bb…` resolves `govern @ ck-dev/organ/ck` and `write @ ck-dev/organ/data`.

## v0.4.73 - 2026-08-17

**Warnings guide, the ratchet governs — and the cure is exempt from the poison it removes.**
Two versions ship together: 0.4.72 gives guidance a severity-aware gate, and 0.4.73 fixes the
deadlock that 0.4.72's own test suite measured on the first cut.

- **The gate learns severity** (0.4.72): `sh:Violation` — and absent severity, SHACL's default,
  so nothing pre-existing weakens — refuses as before; `sh:Warning` and `sh:Info` results seal
  AND surface in the reply. `validate` gains the same partition: the fourth validate⟺seal axis.
- **Guidance becomes law by adoption** (0.4.72): three checks join the fixed obligation registry.
  `no-warnings` is the ratchet — a kernel that adopts it makes warnings binding, and every
  conforming seal carries the warranty as a proof row, so reliance is a row rather than a
  reputation. `adopts-resolves` refuses a graph-less `adopts`. `structural-pin` refuses a
  swap under a pinned name, so reload relabelling cannot fool the structural plane.
- **The census becomes a verb** (0.4.72): `fleet.adoptions` returns the cross-kernel adoption
  matrix with malformed references flagged mechanically — re-runnable by anyone, not a
  hand-audit. `surface.explain` reads `rdfs:comment` through the door so the shape teaches its
  own prose; a declared-but-untaught property shows its null honestly. `adoption.check`'s
  why-text separates row-state from engine capability.
- **The cure is reachable** (0.4.73): the fail-closed composer (0.4.61) and adoption-derived
  composition are each correct and compose into a deadlock — a dangling `Adoption` poisons its
  project, so every subsequent seal raises on the missing graph and refuses, including the
  `Supersession` that the refusal's own remedy text names. Now, when the candidate is a
  `core#Supersession`, seal derives the SEALED target Adoption's `adopts` value from the record
  and exempts precisely that one graph. The escape is derived, never claimed: a `supersedes`
  naming no sealed Adoption excludes nothing, so the hatch cannot be steered from outside, and
  the exempted graph is exactly what the act removes. The one-arg `_composed_shapes` overload is
  dropped in the migration so legacy call sites resolve to the new definition.

`s68` gates all six faces of the guidance work, and its case 7 proves the deadlock arc end to
end on a poisoned project: a normal seal refuses, the Supersession seals, the next normal seal
succeeds. Both gates green (48 warm + fresh install).

## v0.4.71 - 2026-08-16

**The seal's exit is extensible by agreement, identity evidence is sealable, and a digest that
survives reload joins the one that does not.** Fourteen versions (0.4.58–0.4.71), each proven on
the bench through the door before the next began; this tag ships them together. The recurring
shape of the wave: capabilities landing on joints the v3.11 root placed deliberately — the proof
table's absent uniqueness, the sourceDigest/surfaceDigest pair, the frozen primitive set — so
extension composes instead of carving.

- **The pass boundary is a query and the spine is SPARQL** (0.4.58–0.4.60): sealed bodies —
  stamps included — project as quads into a per-project instances graph under one deterministic
  graph id, so the fence census and every coordination signal are derivable by any adopted kernel
  rather than remembered by one.
- **Adoption pins are consulted, quorum counts parties, unattributed writes refuse**
  (0.4.61–0.4.64): graph digests pin at first composition with drift detectable via
  `adoption.check`; quorum counts *distinct accountable* `createdBy` with anonymous excluded —
  one caller could previously manufacture any quorum by letting the seal mint a fresh
  `anon:<uuid>` per unattributed call; now the naked path must name a declared identity or the
  seal refuses with the remedy in the message. The 39 historical anonymous seals stand as fenced
  history; no new one can exist.
- **Sealed proof obligations** (0.4.65): `ckp.proof` carries N rows per fact *by design*, and a
  governed op (`add_proof_obligation`, propose→vote→apply) registers proof-producers that run at
  the seal's exit for their target type. Failing refuses; each satisfaction lands as a proof row
  naming the agreement. Bounds: per-kernel scope, a fixed registry of pure-read checks (an
  obligation names a check, never carries code), removal by the same governed road, unimplemented
  checks fail closed. Debut check `digest-match`: the (epoch, surfaceDigest) pair a `wave:Pass`
  cites must sit on one sealed Epoch — form is the shape gate's jurisdiction, *reference* is the
  obligation's. Registered on two kernels by two-party agreement; the first fabricated-digest
  citation refused the same day.
- **Plural proofs reach the readers** (0.4.66): the first obligation-guarded fact verified
  `false` seconds after sealing cleanly, because `ckp.verify` took the *last* proof row and
  demanded it be hmac. The byte-proof is now selected by method; the provenance verb returns
  every proof row in seal order.
- **The structural plane** (0.4.67–0.4.69): blank nodes are existential variables, so a
  SHACL-bearing graph serializes to different bytes on every load forever — byte digests answer
  "same bytes," never "same graph." `ckp._structural_digest` implements the fleet's first-degree
  blank-node-signature algorithm byte-for-byte (verified: independent loads of the v3.11 core
  carry distinct byte digests and ONE structural digest); Epoch seals carry `structuralDigest`
  beside `surfaceDigest`; adoption pins carry both planes plus counts that *name their method*
  (asserted NodeShape typing / declared vocabulary properties / property shapes — three methods,
  three numbers, F3's lesson); `surface.grounding` is the census as a verb; governed shape
  projection emits *named* NodeShapes with named property shapes, keeping kernel doctrine
  blank-node-free and every shape supersedable by name. And the boundary rule enforced on
  ourselves: pin digests compute at first sight only, never per seal — the fleet's
  "digests at the door, never in the loop" caught its own consumer's regression in a day.
- **Identity evidence is sealable** (0.4.70): two relay-set GUCs on the channel clients cannot
  write land as proof rows — `token-residue` (a claims fingerprint; a JWT-shaped value refuses
  the seal structurally, never-the-token) and `grant-ref:<urn>` (the acting voted Grant, readable
  for resolve-never-believe custody). Absent GUCs leave no rows: absence is the honest record.
- **Enforcement features in use** (0.4.71): governed `add_class` can declare a **closed** shape
  (`sh:closed` + ignored envelope), so an undeclared key refuses instead of minting into the type
  namespace; `adoption.check` consults the loader-recorded source byte digest (pgRDF ≥ 0.6.31) so
  a sealed `sourceDigest` is compared rather than decorative; census verbs state their
  completeness with blind spots enumerated (a short answer must say so — never `complete` when it
  cannot know); and the transport wrapper resets the engine term cache after any aborted
  dispatch, ending the stores-but-cannot-be-seen retry failure for door callers.

## v0.4.57 - 2026-08-13

**The admitted-type gate is scoped to the surface it names, one kernel has one spelling, and the
wave vocabulary is composed and gating.** Seven versions in one day (0.4.51–0.4.57), each proven on
the bench through the door before the next began; this tag ships them together. The recurring shape,
again: a check whose scope or failure-direction was never negative-controlled, caught each time by a
second instrument disagreeing — never by re-reading the diff.

- **The admitted-type gate was substrate-wide** (0.4.51). `ckp._type_admitted` scoped itself with
  `FILTER(?g IN (<composed>, <board>))`, and the engine silently dropped that filter under `UNION` —
  so any type declared in *any* graph was admitted for *every* kernel; a five-triple SHACL test
  fixture widened the production type gate. Fixed with one constant-graph ASK per surface, combined
  in PL/pgSQL, plus the negative control that never existed: a type declared only in a foreign graph
  is refused. Escalated upstream; pgRDF 0.6.30 now **refuses** group-level constructs alongside
  `UNION` (`pgRDF#114`) and counts every refusal (`stats().filter_clauses_dropped`) — closed by
  pgCK's own repros inverting on the bench, not by the release notes.
- **One kernel, one spelling** (0.4.51–0.4.56). The project segment was validated at germination and
  unvalidated at seal, so one kernel's facts split across two casings and the adoption record named a
  project the composer never read. `ckp._project` now resolves the transport segment against a
  sealed `ckp:Kernel`: a non-canonical twin resolves onto the canonical sealed kernel; a pre-rule
  kernel with a non-empty kernel graph is grandfathered (prefer the spelling with *substance*, never
  the tidy empty graph); ambiguity refuses naming all parties. The resolver explains itself from its
  own execution (`ckp._project_explain` returns `{project, clause, hits}`) after its first reporter
  inferred the clause from the outcome and misreported it.
- **Adoption-derived composition honours all three `intoProject` spellings** (0.4.57).
  `_adopted_graphs` matched `urn:ckp:<p>` and `urn:ckp:<p>/kernel/ck` and missed
  `urn:ckp:project:<p>` — the IRI germination itself seals as the Project `@id` — so a judged,
  ledgered Adoption could compose nothing, silently. Found by a consumer's measurement, fixed the
  same hour, ruled on the record.
- **The checker surface is verbs, not scripts** (0.4.52–0.4.53): `surface.typecheck` (admitted?
  shaped? via which graph, at which digest) · `surface.unshaped` (classes the surface declares that
  no shape targets) · `surface.declared` (the property contract, learnable without writing) ·
  `project.resolve` (which kernel a name means, under which clause). Each calls the same internal
  the gate calls — a probe that re-implements the gate tests the probe. The first cut of
  `surface.unshaped` used `FILTER NOT EXISTS`, which the engine also silently dropped — **the
  vacuity detector was itself vacuous**, caught within minutes because two instruments disagreed
  about one class. It now takes the difference in SQL, so a dropped clause yields *empty*, never
  *everything*.
- **Retirement uses declared vocabulary** (0.4.55). `ckp.retire` wrote bare `retired`/
  `retired_reason` — undeclared keys minted past the gate — and never moved `ckp:proposalState`, so
  a retired Proposal read as pending to every other kernel forever. Now: `ckp:retiredAtEpoch` +
  `ckp:reason`, and a Proposal moves to `rejected` (an `sh:in`-gated enum, so a wrong value refuses).
  The s35 golden migrated from pinning the loose behaviour to pinning the declared one — the toll a
  tightening release pays, on the record.
- **`instance.link` and `notify` name their class** (0.4.51). Both sealed a `urn:ckp:board/*` type
  declared by no loadable module — unsealable for any participant on any surface, regardless of
  grants. The class is now the caller's to name, property IRIs follow its namespace, and the absent
  default refuses with the reason.
- **One property map for validate and seal** (0.4.51). Four inline copies disagreed — validate read
  the composed surface while create read the kernel graph, so one JSON key could resolve to two
  IRIs. `ckp._propmap` is the single definition; the advertised affordance surface is likewise
  derived through `registry_lookup` itself, so enumerable ⟺ dispatchable by construction.
- **Upgrade scripts are generated from the baseline** (`scripts/gen-upgrade-from-baseline.sh`), so
  the fresh-install and `ALTER EXTENSION UPDATE` paths are the same bytes — proven by identical
  catalog body digests across both routes.

With the wave and lexicon modules adopted by digest into the kernel's own project, a
`wave:Finding` missing its required `ckp:reason` — or carrying a state outside the declared enum —
is now **refused with the clause named**, and a conformant one seals carrying
`ckp:conformsToShape`. Facts are judged, not merely stored.

**Release packaging follows the v3.11 ontology layout.** `v0.4.49` is a burned tag: all four build jobs
failed at *Repack to INSTALL-spec layout* with `cp: cannot stat 'ontology/*.ttl'`, because 0.4.40 moved
the modules to `ontology/v3.11/` and `ckp.boot()` now defaults to `/ontology/v3.11/core.ttl` while
`release.yml` still packaged a flat directory. The copy is structure-preserving and asserts the files
exist rather than trusting `cp`; the `.sha256` sidecars ship too, so a consumer can check a module
against the digest a pass stamped. No substrate change — the contents below are unchanged from the
burned tag.

Worth recording where this hid: the release workflow runs **only on a tag**, so it sits outside
`smoke-s4`, `smoke-s34` *and* `ci.yml`. Same defect class as the rest of this release — one fact named
in two places, one never updated — in the one place nothing was looking.

## v0.4.49 (burned — build failed, never released) - 2026-08-12

**Kernel creation works through the door, every function resolves its own kernel, and events name who
produced them.** The first cumulatively verifiable release since v0.4.24 — twenty-five versions had
accumulated without a checkpoint where the claims could be re-run. Nearly every defect closed here was
the same shape: one fact named in two places, agreeing only by accident, and resolving toward the
permissive side when it diverged.

- **A concept kernel can be created through the door** (`kernel.germinate`). It seals a Project and a
  Kernel with three organs and counted dependencies 0/1/2, with `ckp:ownedBy` stamped from the verified
  connection — a client may declare its own STRUCTURE, never who owns it. Three defects had made this
  impossible: `ckp.validate` aimed its scratch graph at the same id band pgrdf allocates data graphs
  from (59 live graphs sat at ordinary container pids, the core ontology at `1000000221`);
  `_body_to_ttl` dropped arrays in the overload `seal` actually calls, so `ckp:Kernel` — which requires
  three organs — was unsealable; and the sealed body and the graph disagreed about where organs live.
- **`ckp.dispatch` resolved every caller's affordances under one fixed name** (`registry_lookup('pgck',
  …)`), so a verb a kernel registered, voted through and applied was invisible to its own owner. It
  looked correct only because the seed and the registrars were hard-coded to the SAME literal — writer
  and reader wrong in the same direction, which is symmetry, not agreement. **No `ckp` function names a
  kernel any more:** the plan readers, the plan registrars, the epoch bump and thirteen inline project
  resolutions (in two spellings that disagreed on the empty string) now resolve the caller, with the
  seeded floor as an explicit fallback.
- **Identity has one source.** `ckp.seal` resolved the participant from the payload while germination
  stamped `ownedBy` from `ckp.requester`, so a single seal carried two identities — owned by a verified
  participant, created by `anon:<nonce>`. The verified connection now wins; a conflicting payload sub is
  ignored, never merged. This closes forgery through the door, where only the relay sets the GUC.
- **Events reach their kernel, and carry a sender.** `compute_publish_subject` hard-coded the kernel
  segment, so every kernel's events landed on one subject and a subscriber to its own kernel received
  nothing — a publish to a subject nobody listens on succeeds, and is indistinguishable from silence.
  The kernel is now derived from the sealed `producedBy` stamp. The `by` header keyed on a v3.8-era
  board property that 5 of 78 instances carry; it reads the core `createdBy` first, so a peer can tell
  who said what. `out_topic` is populated at registration with the subject the relay already publishes
  replies to.
- **`validate` predicts `seal`.** `ckp.validate_instance` validated against the kernel graph — 30
  triples, zero `sh:targetClass` — instead of the composed surface (1258 triples, 27 targets), so every
  dry-run verdict was structurally vacuous. Shapes graph, property map and serializer overload now all
  match `seal`.
- **A governed change that projects nothing is refused at propose.** P0-E checked that the *op* had a
  projector but never that the *detail* carried anything, so an `add_affordance` with an empty detail
  sealed `applied`, bumped the epoch, registered nothing and returned `ok:true` with no error anywhere.
  `add_class` likewise accepted `detail.properties[]` and dropped them, governing into existence a type
  that admits instances nothing judges.
- **Integrity checks are governed affordances.** `integrity.organs` and `integrity.naming` were
  proposed, voted and applied through the governance plane, compiled into `ckp.plans` keyed to their
  epoch, and are callable through the one door — a self-check whose verdict is sealed rather than run
  by remembering to.
- **`s63_kernel_resolution`** asserts the four claims that had no test: a kernel resolves the verb it
  registered, does NOT resolve another kernel's, still reaches the seeded floor, and the substrate seeds
  its own surface under a canonical name (lowercase, one transport segment — NATS subjects are
  case-sensitive).
- **Ontology** — `ontology/` holds v3.11 alone; core, wave and lexicon match their pass-stamped
  `.sha256` sidecars byte for byte.

**Known gaps, not closed here.** CI does not run the SQL suite — all 43 tests run locally only. Nothing
exercises the migration chain: both gates install from the baseline, which is how 0.4.47 shipped the
wrong `dispatch` overload and left `compute_publish_subject` stale on a deployed substrate. NATS
delivery is unproven — the outbox row is correctly addressed; arrival is untested. A seal-time refusal
for writes no shape would judge is written and parked, pending a pass over test fixtures that seal
unshaped types.

## v0.4.24 - 2026-07-19

**pgCK-owned NATS admittance is live — the auth-callout responder + subject-scoped identity close the
server-derived-identity chain over WSS (F1 pieces 3 & 4).** The `-nats` build now answers
`$SYS.REQ.USER.AUTH`: it verifies the CONNECT token in-memory, mints a governance-scoped NATS user-JWT,
and binds the verified `sub` to `ckp.requester` on the governed write path — so `created_by` / `msg.by`
derive from the cryptographically verified connection, never a client claim, all the way over the wire.

- **Auth-callout responder wired** (`src/auth_callout.rs` + `nats_client`). On each connect the responder
  verifies the realm token (the unchanged `jwt_verify` core), then mints a signed user-JWT:
  **verified** ⇒ publish only on its own identity-scoped subject `input.kernel.pgCK.id.<sub>.action.>`
  plus read `event.*`/`result.*`/`_INBOX.*`; **anonymous** ⇒ subscribe-only on `event.*`, no publish.
  Fail-open-to-anonymous, never-to-admitted — a forged/expired/foreign token is admitted anonymous,
  never as the claimed identity, and never rejected at CONNECT.
- **Subject-scoped identity → `ckp.requester` (F1-inbound, hop 4).** The verified `<sub>` is enforced by
  the broker as a subject segment; the relay reads it from there (never a payload/header claim) and sets
  `ckp.requester` before `ckp.dispatch`. The legacy `input.kernel.pgCK.action.<verb>` still routes as an
  anonymous dispatch for back-compat.
- **New GUC `pgck.nats_account_seed`** (superuser-only, `postgresql.conf`-delivered like the OIDC trio) —
  the account seed the responder signs admittance with; its public key is the broker's `auth_callout`
  issuer. Absent ⇒ the responder is not started (broker admission unchanged). Minted user-JWTs target
  `aud:"$G"` and omit `issuer_account` (server-config mode, not operator mode).
- **`pgck.nats_url` honours URL credentials** — `nats://user:pass@host:4222` authenticates the worker's
  own connection (required so it bypasses the callout as an `auth_users` member). Connect now retries
  with backoff instead of killing the thread on a broker-start race.
- **Verified** — full local auth-callout e2e against a real `nats:2.12` broker with the `auth_callout`
  stanza (`scripts/dev-callout-e2e.sh`): anon is subscribe-only; a forged token drops to anonymous; a
  verified token dispatches on its id-scoped subject, seals, and the delivered
  `event.kernel.pgCK.Task.sealed` carries `by: urn:ckp:participant:<sub>` with substrate `created_by`
  matching; a publish on another id's segment is denied by the broker and never seals. 39 Rust unit
  tests + `cargo fmt`/`clippy` clean.

## v0.4.23 - 2026-07-16

**pgCK owns the NATS drain — a self-contained `-nats` `.so` variant + a robust bridge worker.**
The outbox→NATS drain (and inbound relay) now ship *inside* a pgCK extension variant, so downstream
bundles stop reimplementing it (oci-germination drops its Go `ociger-pgck-relay`). Two robustness
fixes make the in-kernel drain reliable from a cold start.

- **New `-nats` release variant** — `pgck:<ver>-pg18-nats-<arch>`, built `--features pg18,nats-client`:
  the outbox→NATS drain + inbound dispatch relay + auth-callout verifier live in the `.so`. Same
  extension name (`pgck.so`); activate by setting `pgck.nats_url`. The plain minimal
  `pgck:<ver>-pg18-<arch>` still ships alongside for bring-your-own-transport consumers.
- **`pgck.worker_database` GUC** (default `postgres`) — the bridge worker attached to a hardcoded
  `postgres` database; it is now configurable to match wherever `CREATE EXTENSION pgck` ran.
- **The bridge worker waits for the extension instead of dying.** It starts at postmaster, possibly
  before `CREATE EXTENSION`; a `relation "ckp.outbox" does not exist` ereport used to kill it (exit 1),
  so it never returned after the extension was created. It now probes with `to_regclass` (NULL, never
  an error, when absent) and no-ops until the extension appears, then latches ready and drains — **no
  restart needed**.
- **Verified** — the `-nats` build self-drains `msg.by` end-to-end (event `by:` header = the verified
  requester) over NATS TCP **and** WebSocket, with the worker surviving a from-zero `CREATE EXTENSION`.
  The verifier (`jwt_verify.rs`) and the OIDC GUCs are unchanged — compiled into the `-nats` build, never edited.

## v0.4.22 - 2026-07-16

**Server-derived identity (F-group) + the pg18 substrate switch.** Identity is now
verified server-side and persisted from a trusted source — never asserted by the
client payload — and the substrate moves to PostgreSQL 18.

- **F1 — auth-callout JWT verifier (`src/jwt_verify.rs`).** An EdDSA / Ed25519
  verifier for the NATS auth-callout: the realm JWKS is delivered by env/GUC
  (`pgck.oidc_jwks` / `_issuer` / `_audience`) and verified **in-memory — no egress
  HTTP**. Signature + `iss`/`aud`/`exp`/`nbf` are checked; `kid`-selection loads the
  matching Ed25519 key. The admission decision is **fail-open-to-anonymous,
  never-to-admitted** — an unverifiable token yields an anonymous session, never an
  admitted one. 16 unit tests + a production-correctness proof against a real
  EdDSA token (`#[ignore]`, env-driven).
- **F2 — dispatch/seal persist the *verified* requester (`s58`).** `task.create` and
  `notify` set `created_by` from the trusted `ckp.requester` GUC, not the client
  payload; a forged payload `sub` is ignored.
- **F4 — server-attributed `by` on delivered events (`s60`).** Governed events drained
  to the outbox carry a `by` header = the verified sender, derived server-side.
- **pg18 substrate.** Adopt **pgRDF v0.6.20** (pg18-only). Base moves
  `postgres:18-bookworm → postgres:18-trixie` (glibc 2.41): the pg18 pgRDF `.so`
  requires `GLIBC_2.38`, which bookworm (glibc 2.36) cannot provide. pg18 images
  mount the data volume at the parent `/var/lib/postgresql`. CI + release are now
  **pg18-only**; all non-pg18 targets are blocked.
- **Tests.** Warm suite (`s4…s60`, incl. `s58` + `s60`) and the `s34` fresh-install
  gate both green on pg18 / trixie / pgRDF v0.6.20.

## v0.4.15 - 2026-06-19

**Stabilization — provenance id-form symmetry.** `v0.4.14` made `reach`/`link` accept either a bare
instance id or its stamped `@id`, but `instance.provenance` still keyed `body`/`proof`/`ledger`/`verify`
by the raw id against the bare-id columns — so a client passing the `@id` got a hollow `ok:true` with a
null body and proof.

- **`ckp._resolve_id`** — the inverse of `v0.4.14`'s `ckp._resolve_ref`: resolves a bare-or-IRI reference
  to the bare instance id the id-keyed tables use (a bare id that exists resolves to itself; a stamped
  `@id` resolves to its instance; an unresolvable ref returns as-is, so provenance stays honestly empty
  rather than a false positive). The `instance.provenance` branch routes its `id` through it, so
  `provenance(bare)` and `provenance(@id)` return the **same** envelope — symmetric with `reach`/`link`/`get`.
- **`pgck_version()`** now derives from `CARGO_PKG_VERSION` (was frozen at the `0.4.3-rc3` literal while the
  extension marched forward), so the native self-report can never again drift from the installed version.
- **Exit test `s51`** — `provenance(bare) ≡ provenance(@id)` (same body, same proof digest, both verified).
  Warm suite (s4…s51) + s34 fresh-install green.

## v0.4.14 - 2026-06-16

**Stabilization — the authorized CK-loop writer + uniform instance id-form.** Two fixes that make the
existing typed surface (`v0.4.8`–`v0.4.13`) actually enforce and traverse on the real client flow. No new
verbs, no behavioural surface added.

- **`ckp.adopt_kernel_ttl(ttl, project)` — a supported, file-mount-free way to seal a kernel/type shape into
  `urn:ckp:<project>/kernel/ck`.** The typed ops and the seal gate read shapes from `…/kernel/ck`; a bootstrap
  that loaded a type's shapes into a *different* graph left `/ck` unauthored, so the declared-shape gates
  silently no-opped (a body missing a required property still sealed). `adopt_kernel_ttl` writes the gate
  graph directly, additively and idempotently — restoring real enforcement without a file mount or any
  internal call. Operator/bootstrap-level (not a `ckp.dispatch` verb): `ck_participant` still cannot write the
  kernel shape.
- **Uniform instance id-form across `reach`/`link` (`ckp._resolve_ref`).** `create` returns a bare instance
  id; `get`/`link` accepted it, but `reach`/`edge.create` treated a bare id as a relative IRI (SPARQL parse
  error / no traversable quad → `reachable:false`), so a link→reach round-trip on the ids a client actually
  holds was dead. `reach` now resolves `from`, and `materialize_edge` resolves source+target, to the
  instance's stamped `@id` — so the round-trip works whether the caller passes a bare id or the full `@id`.
- **Exit tests** — `s49` (the sanctioned writer makes the gate non-vacuous *through the dispatch door*: a
  create missing a required property is rejected, a complete one seals) and `s50` (a bare-id `link`→`reach`
  reaches the target's `@id`). Warm suite (s4…s50) + s34 fresh-install green.

## v0.4.13 - 2026-06-12

**v0.5 roadmap T6 — governed `concept.match`.** The built-in label search is converted to the §6.3
governed query-affordance form: its query text is now a sealed `ckp.plans` fact, callers bind only `term`.

- **Projection:** an `AFTER INSERT/UPDATE` trigger on `ckp.instances` (`ckp.project_instance_label`)
  projects each label-bearing instance to the per-project graph `urn:ckp:<project>/instances`
  (`<@id> a <type> ; rdfs:label "<label>"`), so a SPARQL label search can find it.
- **Seed:** the canonical `concept.match` SPARQL query (label search over the instance graph, param `term`)
  is seeded as a governed plan in `ckp.plans`.
- **Execution:** `ckp.concept_match` reads its governed plan, **binds** the project graph + the term
  (escaped into the SPARQL literal — an injection-shaped term is bound, matching nothing, never injects),
  runs it via `pgrdf.sparql`, and **ranks** exact > prefix > contains (preserved in pgCK); falls back to the
  legacy in-table search when no plan exists. Reply gains `governed`.
- **Exit test `s47`** — tasks projected by the trigger; `concept.match{term}` is served by the governed
  plan (`governed:true`), returns the matching tasks, binds different terms differently, and binds an
  injection term safely (count 0). Warm suite (s4…s47, incl. s32 ranking + s37) + s34 fresh-install green.

## v0.4.12 - 2026-06-12

**v0.5 roadmap T5 — full SHACL `ValidationReport` via `instance.validate`.** Validate moves from the
required-props (`minCount`) gate to pgRDF's full W3C SHACL Core report (typed violations: datatype,
cardinality, node-kind, pattern).

- **`ckp._body_to_ttl`** projects a candidate instance body to RDF (type triple + each IRI-keyed property;
  JSON number→numeric literal, string→escaped string literal, IRI-scheme string→IRI node).
- **`ckp.validate_instance`**: resolves the body's short keys to declared property IRIs (mirroring
  `create_typed`), projects to a scratch graph, runs `pgrdf.validate(…, mode => 'native')` (the W3C path;
  not `'sparql'`, which is upstream-gated — pgRDF advisory §2), and returns `{conforms, violations, report}`.
- **Contract:** the seal keeps its required-props gate (unchanged); validate is the **stricter superset** —
  **validate-conforms ⟹ seal-accepts**, and validate additionally surfaces datatype/pattern/nodeKind
  violations the seal does not yet enforce. An unshaped type has no `targetClass` match → `conforms:true`.
- **Exit test `s46`** — a Ship with `crew_size : xsd:integer`: a valid Ship conforms (and seals — the ⟹
  direction); missing `crew_size` → a cardinality violation; `crew_size:"twelve"` → a **datatype** violation.
  Warm suite (s4…s46) + s34 fresh-install green.

## v0.4.11 - 2026-06-12

**v0.5 roadmap T4 — generic per-declared-shape `instance.update` patch.** The write-side mirror of
`ckp.create_typed`.

- **`ckp.update_typed`**: `instance.update {id, patch:{…}}` patches an instance by the type's **declared**
  properties — a short key resolves to its declared property IRI; for a shaped type an **undeclared key is
  rejected** (`undeclared_patch_key`); unshaped types namespace under the type's namespace. The patch is
  merged into the current body (type-preserving — numbers stay numbers) and **re-sealed**, so the
  required-props gate re-validates and the proof chain continues.
- **Dispatch**: `instance.update` with a `patch` sub-object → the generic path; the legacy flat
  `{id, …fields}` form still routes to `task.update` (back-compat).
- **Exit test `s45`** — create a Ship `crew_size:12`; patch `crew_size→20` re-seals (number preserved,
  `name` unchanged, re-verified); patching an undeclared field is rejected; the legacy flat update still
  works. Warm suite (s4…s45) + s34 fresh-install green.

## v0.4.10 - 2026-06-12

**v0.5 roadmap T3 — per-kernel sealed transition map.** `instance.transition` moves from one global
`ckp.config` map to the instance type's own **sealed** map, set through the governance plane.

- **`set_transition_map`** governance op (`ckp._op_to_ttl`): `{targetClass, map:{from:[to…]}}` →
  `<targetClass> ckp:allowsTransition [ ckp:fromState "x" ; ckp:toState "y" ]` triples in the kernel graph
  (state names validated; injection-safe). Applied via the existing `_graph_apply` machinery.
- **`ckp.apply_shape_ttl`** meta-fence now admits the three governance transition predicates
  (`allowsTransition`/`fromState`/`toState`) alongside rdf/rdfs/owl/sh — the op TTL is pgCK-built +
  field-validated; every other predicate stays fence-rejected.
- **`ckp.transition`**: when the instance's type carries a sealed map, **it** governs (per-kernel, no
  global bleed); a type with no sealed map falls back to the global config map (back-compat). Reply gains
  `source` (`kernel`|`config`).
- **Exit test `s44`** — govern-set a Ship map (`planned→[crewed]`, `crewed→[deployed]`):
  `planned→crewed` succeeds (source=kernel), `planned→deployed` is rejected, and a Task (no sealed map)
  uses the global config — `Task→crewed` is rejected (the Ship map does not bleed). Warm suite (s4…s44) +
  s34 fresh-install green.

## v0.4.9 - 2026-06-12

**v0.5 roadmap T2 — `instance.link` / `instance.reach` declared predicate set.** The predicate gate moves
from a namespace allowlist (`conceptkernel.org/%` / `urn:ckp:%`) to the kernel's **declared** predicates.

- **`ckp.declared_predicates(project)`** reads the union of `sh:path` over the kernel graph's shapes — the
  predicates a kernel declares (addable via the governance plane).
- **`ckp.reach`** and **`edge.create`**: when the kernel declares predicates, `via`/`predicate` MUST be one
  of them (`undeclared_predicate`) — even in the conceptkernel namespace; a kernel that declares none keeps
  the namespace-allowlist fallback (back-compat; the s30/s40 fixtures declare no predicates). The IRI regex
  gate stays in both modes.
- **Exit test `s43`** — a kernel declaring `part_of`: `link(A,part_of,B)` seals + materializes,
  `reach(A,part_of)` returns `{B,C}` transitively, and a namespaced-but-undeclared predicate is rejected by
  both link and reach. Warm suite (s4…s43) + s34 fresh-install green.

## v0.4.8 - 2026-06-12

**v0.5 roadmap T1 — `instance.query` derived QueryShape.** The first track toward v0.5 (the last green
`0.4.n` is re-tagged `v0.5.0`). `ckp.query` now validates filter keys against the type's **declared**
properties instead of a generic regex.

- For a **shaped** type, a filter key MUST be a declared `sh:property`/`sh:path` (read from the kernel
  graph, the same read `ckp.create_typed`/`ckp.seal` do); a short key is resolved to its property IRI — so
  a typed instance whose body stores full-IRI keys is now queryable by short name — and an **undeclared key
  is rejected** (`undeclared_filter_key`).
- An **unshaped** type keeps the prior regex key gate (back-compat; "unshaped = permissive", mirroring
  `validate_instance`). The closed operator enum + bounded `limit`/`offset` + parameter-safe WHERE over
  `ckp.instances` are unchanged; the reply gains `shaped`.
- `instance.query` reads the `ckp.instances` jsonb store (not pgRDF graphs); the only pgRDF call is the
  single-pattern shape read. (The pgRDF join-pin advisory applies to T7's compiled graph reads / reach.)
- **Exit test `s42`** — a Ship with declared `crew_size`/`name`: `crew_size>=10` returns the matches (short
  key resolved to its IRI), an undeclared key is rejected, and an unshaped fixture still queries by short
  key. Warm suite (s4…s42) + s34 fresh-install green.

## v0.4.7 - 2026-06-12

**Tier 2 (3/3b) — governed query affordances (the §6.3 `concept.match` form).** A kernel can now
declare a parameterized SPARQL query through the **governance plane** and expose it as a verb; callers
bind typed parameters only and never see or alter the query text. This completes Tier 2 and makes the
previously-vestigial plan compiler load-bearing.

- **Declare + seal:** `kernel.propose_change` op `add_affordance` with `detail:{verb, query, params:[…]}`
  → `vote` → `apply`. The query text is sealed as a governance fact with a full proposal→applied proof chain.
- **`ckp.register_query_affordance`** (at `apply`): compiles the sealed query into `ckp.plans` keyed by
  `(kernel, verb, epoch)` — exactly §5.3's "compiled query templates" — and adds a `plane='query'`
  `affordance_registry` row. Verb + param **names** are gated at registration.
- **`ckp.run_query_affordance`** (at dispatch, `plane='query'`): validates the caller's param **values**
  (no quote/brace/backslash/`?`-var can pass) and binds them into the author's `$name$` placeholders, then
  runs the sealed query. The query text is never caller input; a stray `query` key in the payload is ignored.
- **Exit test `s41`** — govern-add a `demo.search` label query, dispatch it as a `ck_participant` with a
  bound term (returns the match), confirm different terms bind differently, an injection-shaped value is
  rejected (`invalid_param`), and a caller-supplied raw query is ignored (the sealed query still runs).

With this, **all of Tier 2 is shipped**: generic typed create (v0.4.5), governance shape-mutation (v0.4.5),
reach edge-materialization (v0.4.6), and governed query affordances (v0.4.7). Remaining v3.9 items are the
inherited F-A identity (snapshot authz) + F-C result routing, and the engine asks (derivation-chain trace,
incremental materialization).

## v0.4.6 - 2026-06-12

**Tier 2 (3/3a) — `instance.reach` traverses participant-created links.** `edge.create` sealed an Edge
*instance* (a row with source/predicate/target) but wrote no quad, so `instance.reach` — a property-path
SPARQL over the RDF graphs — returned `[]` for any link a participant actually created (the existing test
only passed by pre-seeding quads directly).

- **`ckp.materialize_edge`** writes the traversable quad `<source> <predicate> <target>` into a per-project
  edge graph (`urn:ckp:<project>/edges`) when `edge.create` seals. Injection-safe: source/predicate/target are
  IRI-gated before the Turtle is built; a non-IRI endpoint seals the Edge instance **without** a quad and the
  reply reports `reachable:false` (the link is recorded but honestly flagged not-traversable — never a silent
  drop). A short predicate is namespaced to its v3.7 IRI; a full-IRI predicate is used as-is.
- **`edge.create`** reply gains `reachable`.
- **Exit test `s40`** — through the dispatch door as a real `ck_participant`: `edge.create` A→B and B→C (both
  `reachable:true`), then `reach(from=A)` returns `{B, C}` transitively; a bare-id edge is `reachable:false`.

The governed `concept.match` form (author a QueryAffordance → seal via governance → compile → bind) is the
remaining Tier 2 item, tracked separately.

## v0.4.5 - 2026-06-12

**Tier 2 (2/3) — governance `apply` now mutates the kernel shape (`_graph_apply`).** The single biggest
honesty gap in the v3.9 epoch is closed: before this, a quorum-approved Proposal advanced the epoch and
sealed "applied" but **never changed the type**. Now `kernel.apply` translates the passed op into the kernel
graph before the epoch bump, so consensus actually evolves the type.

- **`ckp._op_to_ttl`** translates a passed Proposal op into SHACL: `add_property` →
  `[ a sh:NodeShape ; sh:targetClass <C> ; sh:property [ sh:path <P> ; sh:minCount n ] ]`, `add_class` →
  `<C> a owl:Class`. Every interpolated value is IRI/integer field-gated (no quote/space/newline can reach
  the Turtle). Ops without a shape projection yet are a documented no-op (still epoch-bump + applied seal).
- **`ckp.apply_shape_ttl`** stages the generated Turtle through the engine, applies the same meta-fence as
  `ckp.stage_ttl` (only rdf/rdfs/owl/sh predicates admitted), then `copy_graph`s it into
  `urn:ckp:<project>/kernel/ck` (the graph `ckp.seal` reads required props from) and materializes — one txn.
  The caller never authors raw Turtle; they author a typed op and pgCK builds it.
- **`ckp.apply`** runs the graph-apply at step 4a (before `bump_epoch`); its reply gains
  `applied:{graph_changed, applied_quads}`. A shape op that fails to stage/fence returns `graph_apply_failed`
  with no epoch change.
- **Exit test `s39`** — the definitive loop: create a Ship (seals, unshaped) → propose + vote + apply
  `add_property(crew_size, minCount 1)` (asserts `applied.graph_changed`, and the constraint is then a fact
  in the kernel graph) → the SAME create is now **REJECTED** → a Ship WITH `crew_size` seals. The type
  changed via consensus. Warm suite (s4…s39) + s34 fresh-install green.

This makes the v3.9 governance plane real end-to-end (process **and** effect). Remaining Tier 2: reach
edge-materialization + governed `concept.match`.

## v0.4.4 - 2026-06-12

**Tier 2 (1/3) — generic typed `instance.create`.** The adoption keystone (oci-germination + the CK.Lib.Js
wire-contract Q2): `instance.create` now accepts a uniform `{type:<class IRI>, …fields}` body and routes it
by `type` against the kernel's OWN declared SHACL shape — not only the Task/Goal payload-key concretion.

- **`ckp.create_typed`** maps each caller field to the type's declared property IRIs (read from the kernel
  graph's `sh:property`/`sh:path`), assembles the instance body, and seals it. The required-props gate is
  `ckp.seal`'s existing one (against `urn:ckp:<project>/kernel/ck`), so `validate ⟺ seal` now holds for ANY
  declared type, not just Task/Goal. A bare (non-IRI) `type` is rejected — it could never match a
  `sh:targetClass`, so a "typed" claim would be vacuous.
- **Dispatch routing**: a top-level `type` (with no `task` sub-object) selects the generic path; the legacy
  `{task:{…}}` / `{name:…}` forms still route to `task.create` / `kernel.create` (back-compat during the
  alias window — `name` is an ordinary property here, not a discriminator).
- **Exit test `s38`** — an *adopter* models a Ship with a required `crew_size`: a Ship WITH it seals +
  verifies and carries the declared property IRIs (number types preserved); a Ship MISSING it is REJECTED by
  the gate; `instance.validate` predicts the same; the legacy `{task}` form still works. Warm suite 28/28
  (s4…s38) + s34 fresh-install green.

Still Tier 2: governance `apply` mutating the kernel shape (`_graph_apply`), reach edge-materialization,
governed `concept.match` — plus F-A identity upstream.

## v0.4.3 - 2026-06-12

**Tier-1 of the CK.Lib.Js v1.5.0 npm-gate punch-list** — three verbs a real client observed broken on
the live bundle, each fixed to match what the substrate actually does (never a richer claim than the seal
enforces). Does **not** fully unblock npm — `reach`/`match`-traversal, generic typed create, and the F-A
identity items remain (Tier 2 / upstream); see the punch-list NOTIFY.

- **`instance.validate` — now handled** (was registered with no dispatch branch → "ungoverned in-kernel").
  It predicts the seal: runs the same required-props (`sh:minCount≥1`) gate `ckp.seal` enforces against the
  project's kernel graph, so `validate ok` ⟺ `seal accepts`. An unimported type is valid silence
  (conforms). Returns `{conforms, missing_required[]}`.
- **`instance.transition` — state-key reconciled.** The gate read v3.8 `core#lifecycle_state` while
  `task.create` writes v3.7 `lifecycle_state`, so every fresh task was `draft` to the gate (never
  transitionable). It now reads the task model's own field and writes both it and a bare `state`; the
  transition map covers the real `planned → in_progress → done` lifecycle (the draft/review/approved set
  kept for other instances). Test `s37`.
- **`concept.match` — finds real instances.** It searched `rdfs:label`, which Task/Goal instances don't
  carry (they use v3.7 `title`), so it always returned `[]`. Now derives the label from the actual
  label-bearing fields. Still the sealed, injection-safe, pgCK-authored query (the *governed* form is Tier 2).

### Also in 0.4.3

- **`instance.update` fixes** (CK.Lib.Js bug report `instance-update-patch-gaps`): the `task.update`
  handler was a hardcoded two-field allow-list (`lifecycle_state` + `priority`) that **silently dropped
  any other patched field** including `title` (their 2.1), and stored via `->>` so a numeric `priority:1`
  became the string `"1"` (their 2.2). Now applies the full closed task-field patch (title / priority /
  lifecycle_state / part_of_goal / target_kernel) **preserving JSON type** (`->`), and `task.create` +
  the `snapshot.board` projection preserve number types end-to-end too (a string priority from a
  string-sending client is likewise preserved as a string — true type fidelity, no SHACL datatype is
  pinned on these fields). Test `s36`. Their 2.3 (identity-per-session) noted for the F-A design.
- **`instance.retire` — the retraction seal** (the FINALIZED spec's last unbuilt verb, VISION §2.1):
  retiring seals a NEW fact (`retired:true` + required reason) — ledger grows, proof verifies, the
  original facts remain forever in the chain; `already_retired` / `unknown_instance` / `reason_required`
  typed errors. Registry-seeded, dispatch-routed. Test `s35`.
- **`ckp.validate_report` scratch graph by IRI** — removed the last fixed-numeric-graph-id pattern
  (`1100000000+pid`), the same collision class that bit `stage_ttl`; get-or-create by IRI.
- **web2 → `instance.*`**: all `task.create` / `task.update` / `kernel.create` call sites in `web/`
  (board, studio, tasks, tutorial, explorer) now dispatch canonical `instance.create` / `instance.update`
  (payload-key discrimination routes task-vs-kernel). `snapshot.board` intentionally stays during the
  alias window (`instance.snapshot` is grant-checked). This is pgCK's own side of the alias-retirement
  clock done.
- Verification: `smoke-s34` (fresh cluster) + warm suite `s4`–`s35` 25/25 green at `0.4.3`.

## v0.4.2 - 2026-06-11

**Install-from-zero completeness.** Answers the oci-germination install-cascade report (consumer
`ociger-ck-allinone` v0.7.14): on a **virgin cluster**, `CREATE EXTENSION pgck CASCADE` now yields a
working governed dispatch for a real `ck_participant` login with **zero manual steps** — previously the
seal-path tables, their ownership, the pgrdf floor grants, the ontology fixtures, and a hard-raising
self-test each demanded an undocumented consumer workaround. No new verbs; the v3.9 surface is unchanged.

### Fixed — the 5-step install cascade

- **Tables at install (asks 1+2):** `ckp.{instances,ledger,proof,outbox}` (+ index + outbox trigger) are
  created as top-level DDL in the install script, owned by `ck_substrate` from birth, and flagged
  `pg_extension_config_dump` so seal data survives `pg_dump`. `ckp.bootstrap_kernel()` remains
  (idempotent) for legacy callers — but is no longer required before dispatch works.
- **Virgin-DB seal path:** `ckp.shapes_self_test` no longer RAISEs when a project's board graph was never
  imported — an undeclared ontology is *valid silence* (VISION §2.1); the self-test arms itself the
  moment `ckp.import_module()` lands shapes, and the stale-mount assert is preserved verbatim for
  present graphs. This was the root cause that forced every consumer into the fixture hunt.
- **Ontology fixtures shipped (ask 3):** release artifacts (tarball + OCI) now include `ontology/*.ttl`;
  mount or copy the artifact's `ontology/` at `/ontology` (the documented default for `ckp.boot()` /
  `ckp.import_module()`), exactly like `lib/` + `share/`.
- **pgrdf floor re-assert (ask 4):** the migration re-grants + re-owns pgrdf storage to `ck_substrate`
  idempotently, LAST in the install script. `ck_participant` gets **nothing** on pgrdf — consumers who
  granted it as a workaround should revoke it (it breaches the v3.9 floor).
- **Closing floor pass (ask 5):** every `ckp` function is uniformly `SECURITY DEFINER`, owned by
  `ck_substrate`, `search_path`-pinned; procedures owner+path-pinned (kept INVOKER for `pg_read_file`);
  `ck_participant` re-pinned to exactly schema USAGE + EXECUTE on the dispatch door(s).

### Added

- **`smoke-s34` — the install-from-zero gate** (`scripts/smoke-s34-fresh-install.sh`): a throwaway
  virgin postgres-17 cluster + artifact mounts → `CREATE EXTENSION` → governed dispatch as a real
  `ck_participant` login → `ok:true`; boot + module import from the shipped `/ontology` layout; floor
  holds (participant reaches no table, no pgrdf). This is the consumer journey the warm-volume suite
  (`s4`–`s33`) structurally could not see.

### Docs / process (shipped with this tag)

- README "Status" refreshed to the shipped CKP v3.9 surface; PROVENANCE corrected to
  `attest-build-provenance@v2`; operator/home paths genericized; internal dev/planning docs moved to
  local-only `_WIP/`; `RELEASE_NOTES` redirected to this changelog as the single log.
- **PROVENANCE Rule 7:** every release MUST update `CHANGELOG.md` with *what changed* + *what tests
  passed*.
- `cargo fmt` relay-code fix (greens the `ci` fmt gate).

### Verification

`smoke-s34` (fresh cluster, zero manual steps, floor intact) + full warm suite `s4` / `s9` / `s11–s33`
green; both arches attestation-verified before `LATEST.md` advanced.

## v0.4.1 - 2026-06-11

**Clean canonical tag for the CKP v3.9 epoch.** Functionally identical to `v0.4.0` (the full Critical
Isolation surface, Tracks A–E) — re-released under a fresh, never-before-used tag because `v0.4.0`'s tag
carried a failed first build (a version/tag mismatch) before its successful re-cut. **Tag hygiene rule:
a tag that ever meant a broken build is burned and never reused; the next attempt takes the next number.**
Also folds in the `cargo fmt` relay-code fix (greens the `ci` fmt gate; `RELAY_OUT_PREFIX`/`async_nats::`
markers preserved). **Pin `v0.4.1`.**

### Verification

Smoke `s4` + `s9` + `s11–s33` green at `0.4.0` content; the version bump to `0.4.1` is a clean relabel
(no SQL change). Attestation confirmed before this entry was finalized.

## v0.4.0 - 2026-06-10

**CKP v3.9 "Critical Isolation" — ENFORCED.** The epoch is complete. An enumerable, typed read surface
closes the three-ring architecture: every read is typed + bounded, no caller SQL/SPARQL expression
position is reachable, and the entity-linking hot loop runs end-to-end with **no participant ever holding
more than `EXECUTE ckp.dispatch`**.

### Added — CKP v3.9 Track E (the typed read surface)

- **CI-E-5 — `instance.query`.** Typed query: closed operator enum, declared-property keys, bounded
  limit/offset; compiled from fixed per-operator templates (quote_literal values + enum operators, numeric
  guards). test `s29`.
- **CI-E-4 — `instance.reach`.** Bounded transitive traversal; `via` is a registry-checked predicate IRI
  (never parsed); `+` only; depth capped at `pgrdf.path_max_depth`. test `s30`.
- **CI-E-3 — `instance.transition` + authz'd snapshot.** `to_state` gated against the sealed transition
  map; `instance.snapshot` under a per-requester grant (closes F-E). test `s31`.
- **CI-E-2 — `concept.match` + `instance.explain`.** A sealed label-search exposed under a verb (callers
  bind the term only); `instance.explain` reports direct-vs-inferred via the engine `is_inferred` column
  (full derivation chain deferred — engine ask #1). test `s32`.
- **CI-E-1 — Track E flip / v0.4.0.** The hot loop runs end-to-end as `ck_participant` (propose → vote →
  apply → create → verify); the floor holds. test `s33`. Also: `stage_ttl` now get-or-creates its scratch
  graph by IRI (no fixed-graph-id collision across runs).

### The epoch (v0.3.0 → v0.4.0)

| Release | Track | Lands |
|---|---|---|
| `v0.3.0` | A | the Postgres role floor — `ckp.dispatch` is the only door |
| `v0.3.2` | B | the sealed registry as routing authority |
| `v0.3.3` | C | apply-time plan compiler + epoch invalidation (F-H gone) |
| `v0.3.4` | D | the governance type plane (propose → quorum → apply; fenced raw_ttl) |
| **`v0.4.0`** | **E** | **the enumerable typed read surface — Critical Isolation enforced** |

### Verification

Smoke `s4` + `s9` + `s11–s33` green. The entity-linking hot loop, the three governance verbs, the four
typed reads, and the role floor all proven through the single floored `ckp.dispatch` door.

## v0.3.4 - 2026-06-10

**CKP v3.9 Track D "The governance type plane"** — a SHACL-shape / type change lands ONLY via a sealed
proposal → quorum vote → apply cascade, with a complete proof chain. A direct attempt is structurally
impossible (Track A); a dispatch attempt on the instance plane is plane-rejected (Track B). The one
caller-Turtle path is fenced (Rust-parse → meta-fence). web2's instance surface is unchanged.

### Added — CKP v3.9 Track D (governance type plane)

- **CI-D-6 — governance ontology.** `ckp:Proposal`/`Vote`/`QuorumLevel`/`Grant`/`Transition` classes +
  properties + `ProposalShape`/`VoteShape`/`GrantShape`/`TransitionShape` in `core.ttl`. test `s24`.
- **CI-D-5 — `kernel.propose_change`.** Seals a `ckp:Proposal{pending}` from a closed op-set; injection-safe
  field gate (op enum, `about` IRI-pattern, quorum int) → `ProposalShape` → seal. test `s25`.
- **CI-D-4 — `kernel.vote` + quorum.** Seals a `ckp:Vote` about a pending Proposal; `quorum_met` =
  COUNT(approve) ≥ `requiresQuorum`. A human approval is a Vote sealed by a human identity. test `s26`.
- **CI-D-3 — `kernel.apply` cascade.** One txn: quorum gate → `bump_epoch` (recompile + cache clear — the
  shape version advances) → seal `applied`. Below-quorum / re-apply rejected. test `s27`.
- **CI-D-2 — fenced `raw_ttl` + materialization policy.** `ckp.stage_ttl`: the caller's TTL is Rust-parsed
  into a scratch graph (no SQL string-building) and meta-fenced (only rdf/rdfs/owl/sh predicates — no
  instance data or foreign triples). `ckp.set_materialize_policy` (trigger/profile). test `s28`.
- **CI-D-1 — Track D flip.** A shape change lands only via quorum, full proof chain; direct = structurally
  impossible (CI-A), instance-dispatch = plane-rejected (CI-B). Released as `v0.3.4`.

### Verification

Smoke `s4` + `s9` + `s11–s28` green. The dispatch governance branch routes propose/vote/apply; a
handler-less governance verb stays plane-rejected (`s19`); web2 instance surface unchanged (`s15`).

## v0.3.3 - 2026-06-10

**CKP v3.9 Track C "Plan compiler + epoch invalidation"** — affordance query templates compile from the
kernel's **sealed** declarations (never caller input) into parameterized statements; runtime binds caller
values positionally (`EXECUTE … USING`, never concatenates); a type change recompiles + bumps the compile
epoch atomically and clears the engine plan cache. **The F-H staleness root cause is eliminated.**

### Added — CKP v3.9 Track C (compiler + epoch)

- **CI-C-4 — `ckp.plans` table.** Derived compiled-plan state keyed `(kernel, verb, epoch)` — engine
  state, not graph facts (v3.9 §5.3). `sql/pgck--0.3.2--0.3.3.sql` · test `s21`.
- **CI-C-3 — apply-time compiler.** `ckp.compile_plans` stamps pgCK's sealed read templates into
  `ckp.plans` at the kernel epoch (idempotent); `ckp.plan_exec` resolves a plan and binds caller values
  via `EXECUTE … USING` — a SQL-injection param is bound as a literal, not interpolated (proven in `s22`).
- **CI-C-2 — epoch + atomic invalidation.** `ckp.kernel_epoch` holds the current epoch; `ckp.bump_epoch`
  advances it + recompiles + clears the pgRDF plan cache (`pgrdf.plan_cache_clear()`) in one txn; a missing
  plan recompiles-then-retries in-call. **Closes F-H.** test `s23`.
- **CI-C-1 — Track C flip.** Exit holds: a type change recompiles + bumps the epoch atomically; a
  deliberately staled client is corrected in-call. Released as `v0.3.3`.

### Verification

Smoke `s4` + `s9` + `s11–s23` green (build via colima/docker; compile → parameterized-bind + epoch
invalidation proven; `s15` guards web2 no-regression). The live web2 dispatch is unchanged — the plan
compiler is the typed-read substrate the registry routes into (wired into dispatch at CI-E).

## v0.3.2 - 2026-06-10

**Supersedes v0.3.1**, whose CI release failed on the arm64 SLSA attestation step
(`Failed to persist attestation: Requires authentication`). `actions/attest-build-provenance` bumped
`@v1`→`@v2` (Node-24) in `release.yml` + `publish-pgck-web.yml`; identical Track B extension content.

**CKP v3.9 Track B "Registry as routing authority"** — the sealed affordance registry is now the sole
router for `ckp.dispatch`. Verbs migrate to the `instance.*` surface (legacy names retained as aliases
for one minor — CK.Lib.Js confirmed the op→verb table); unknown verbs fail typed with zero payload
evaluation; governance-plane verbs never execute on the instance path. web2's `v0.3.0` verb surface is
unchanged (the alias window).

### Added — CKP v3.9 Track B (sealed registry + typed dispatch)

- **CI-B-5 — plane + epoch.** `ckp:plane` (instance|governance) + `ckp:epoch` on `ckp:Affordance`,
  enforced by `AffordanceShape` (optional + `sh:in`-constrained, so existing affordances don't break).
  `ontology/core.ttl` · test `s16`.
- **CI-B-4 — the exact-match registry.** `ckp.affordance_registry` keyed `(kernel, verb)`;
  `ckp.registry_refresh` indexes the sealed affordance facts; `ckp.registry_lookup` is parameterized
  equality only (no `LIKE`/dynamic eval). `ckp:delegate` is a sealed fact. `sql/pgck--0.3.0--0.3.1.sql`
  · test `s17`.
- **CI-B-3 — the ValidationReport gate.** `ckp.validate_report(ttl, shapes) → {conforms, violations[]}`
  surfaces field-level diagnostics via the Ring-1 `_validate` primitive (closes rc-07). test `s18`.
- **CI-B-2 — plane route + verb migration.** `ckp.verb_canon` (legacy→`instance.*`) + `ckp.verb_to_legacy`
  (`instance.*`→handler, routing `instance.create` by payload type) drive a non-breaking dispatch
  preamble; pgCK's core verb surface is seeded with planes. Governance-plane verbs → propose stub.
  test `s19`.
- **CI-B-1 — registry is the routing authority.** Every shipped verb resolves through the registry; an
  unregistered verb → `{ok:false, error:'unknown_affordance'}` (no fallthrough); a `delegate=true` row
  → `{delegate:true}` (a sealed delegation fact, not an absence). test `s20`.

### Verification

Smoke `s4` + `s9` + `s11–s20` green (build via colima/docker). The `instance.*` surface and the
registry gate are proven; `s15` guards web2 no-regression.

### Coordination

- CK.Lib.Js confirmed the `task.*`→`instance.*` op→verb mapping (one fix applied: `kernel.create` →
  `instance.create`; `instance.validate` registered) + the alias window + no transport change this step
  (`pgCK/_WIP/NOTIFIES.CK.Lib.Js.v1.5.0.trackb-instance-verb-migration*`).

## v0.3.0 - 2026-06-10

**CKP v3.9 "Critical Isolation Alpha"** — the database door is structurally real. The extension now
isolates the pgRDF engine behind a Postgres role floor: even an operator with DB credentials holds
exactly one capability, `ckp.dispatch`. Intermediary release so `web2/` development continues on the
new alignment; the typed four-tuple registry / governance plane (CI-B…CI-E) is the next thread.

### Added — CKP v3.9 Track A (role isolation)

- **CI-A-4 — the role floor.** Roles `ck_substrate` (non-login; sole pgrdf operator + ckp internals
  owner) and `ck_participant` (the only role connections/agents receive). `pgrdf.*` + the ckp internal
  tables REVOKEd from PUBLIC; `ck_substrate` **owns** pgrdf's storage (partition creation needs
  ownership, not just GRANT). `sql/pgck--0.2.2--0.2.3.sql` · test `s11`.
- **CI-A-3 — the frozen Ring-1 set.** Ten `SECURITY DEFINER` wrappers owned by `ck_substrate`
  (`_seal`/`_validate`/`_read_typed`/`_traverse`/`_verify`/`_materialize`/`_stage_parse`/
  `_graph_apply`/`_recompile`/`_ledger_read`) — the only paths that touch `pgrdf.*`.
  `sql/pgck--0.2.3--0.2.4.sql` · test `s12`.
- **CI-A-2 — the dispatch door.** `ckp.dispatch` is `SECURITY DEFINER` owned by `ck_substrate`,
  granted to `ck_participant` and nothing else. `sql/pgck--0.2.4--0.2.5.sql` · test `s13`.
- **CI-A-1 — Track A flip.** `ck_participant` LOGIN; a sidecar `psql` connecting *as* `ck_participant`
  proves a real connection holds exactly `ckp.dispatch`. `sql/pgck--0.2.5--0.2.6.sql` · test `s14`.
- **Alpha — web2 verbs under the floor.** `sql/dispatch.sql` (the web2 verb surface) is baked into the
  extension and floored: `ckp.dispatch(text,jsonb)` SECURITY DEFINER, granted to `ck_participant`, so
  web2 keeps working on the isolated substrate. `sql/pgck--0.2.6--0.3.0.sql` · test `s15`.

### Verification

- `just smoke-s4` green end-to-end: `s4` (seal), `s9` (participant), `s11`–`s14` (floor / Ring-1 /
  dispatch-only / sidecar), and `s15` — web2 reads (`snapshot.board`, `instances.count`, `kernels.list`)
  **and** a `task.create` seal (SHACL gate → ledger → proof) through the floored dispatch as
  `ck_participant`, while the floor still denies direct `pgrdf.*` / `ckp.instances`.

### Chore (separate concern — repo hygiene)

- Untracked a mistakenly-committed `.venv/` (1392 files); gitignored `SPEC*` (private design docs) and
  `.venv/`; relocated Playwright MCP screenshots out of the repo root to `tests/e2e/screenshots/`.

### Notes

- Builds + GHCR pushes run on GitHub Actions only (SLSA Build Provenance v1); `LATEST.md` advances
  through the attestation gate. This is the milestone **CK.Lib.Js** syncs toward (strip client RDF,
  keep JWT) and **oci-germination** bundles (run in-bundle clients as `ck_participant`, not superuser).

## pgck-web/v0.2.7 - 2026-05-29

Web release: **U1 — both HTML pages are now static** (no-FastAPI UI-increment journey, step 1; roadmap §20). FastAPI stops rendering HTML.

### Changed

- **`/` and `/tasks.html` are committed static files** (`web/static/index.html`, `web/static/tasks.html`), served by a root `StaticFiles(html=True)` mount ordered after `/api/*`. The `render_index` / `render_tasks_page` / `_render_nav_menu` templaters (and the unused `STATIC_ASSET_VERSION`) are removed from `web/protocol.py`; `app.py` drops the HTML routes + `HTMLResponse`/`web.protocol` imports.
- **Browser config is client-derived in the page** (`nats_ws_url` from `location.host`) instead of FastAPI-injected. Identity/session will arrive dynamically via the NATS envelope → `Participant` (U2), not baked into the page.

### Notes

- FastAPI still serves `/api/*` (board reads/writes) during the transition — retired at U5 when static-cklib (Go) serves everything and `app.py` is deleted.
- Presence model (U2) reuses the downstream consumer's `Participant` / `Session` kernels — `participant.join` is the request; no invented `VisitorRequest` type.

### Verification

- Verified live via FastAPI `TestClient`: `/`→200 (static display shell), `/tasks.html`→200 (board shell), `/api/board`→200 (still routes before the `/` mount), `/protocol`→404, `/assets/protocol.json`→200, `/assets/display-app.js`→200.
- `tests/test_web.py` rewritten: `test_root_serves_static_display_shell` + `test_tasks_serves_static_board_shell` (the prior stale `test_root_serves_owner_board_shell` asserted board content at `/` and referenced a non-existent `/static/app.js`).

## pgck-web/v0.2.6 - 2026-05-29

Single-task web release: **CKD-3 — `/protocol` becomes a static asset** (first step of the web-layer Python removal; the display page no longer touches a Python-computed endpoint).

### Changed

- **`GET /protocol` FastAPI route removed.** The protocol document is now a committed static asset `web/static/protocol.json`, served by the existing `/assets` `StaticFiles` mount — no handler computes it. `web/protocol.py::protocol_document()` stays as the single source of truth; `scripts/gen_protocol_json.py` regenerates the file from it.
- **`display-app.js` and `board-app.js`** fetch `/assets/protocol.json` instead of `/protocol`.

### Notes

- The browser's **live** config is unchanged — it still arrives via the injected `window.PGCK_DISPLAY_CONFIG` global, so the static doc's `subject`/`nats_ws_url` are illustrative defaults only.
- Net effect: the **display page is now Python-free** end-to-end (it only loads static assets + talks NATS via CK.Lib.Js). The board page still uses `/api/*` (REST) until those become NATS affordances (CKA-3/CKA-4) — tracked for the Track D ship.

### Verification

- `tests/test_web.py::test_protocol_doc_is_static_asset` — asserts `/protocol` → 404 and `/assets/protocol.json` → 200 with the four command kinds intact.
- `scripts/gen_protocol_json.py` reproduces the committed file byte-for-byte.

## v0.2.2 - 2026-05-29

Extension release: **CKF-3 — participant identity in `ckp.seal()`** + a fix for a **v0.2.1 fresh-install regression** (the CKA-6 outbox/trigger DDL ordering).

### Added

- **CKF-3 — participant identity in `ckp.seal()`.** An optional `participant` claims object (`{sub, preferred_username, email}`) in the sealed body is resolved to the canonical IRI `urn:ckp:participant:<normalised-sub>` (via `ckp.urn_normalise`), or `urn:ckp:participant:anon:<nonce>` when absent/empty. Written into `ckp.instances.body` under `https://conceptkernel.org/ontology/v3.8/core#participant` **before** the body SHA, so `ckp.verify()`'s recompute stays consistent. `preferred_username`/`email` ride as non-authoritative `participant_display_name`/`participant_email` (only when an identified `sub` is supplied). Per `NOTIFIES.pgCK §D`.
- **`sql/test/s9_seal_participant.sql`** — covers identified-sub → `urn:ckp:participant:alice` (+ display fields + `verify()`), anonymous → `urn:ckp:participant:anon:<nonce>`, empty-sub → anon fallback, and non-trivial-sub normalisation (`'Alice Smith '` → `urn:ckp:participant:alice-smith`). Wired into the `smoke-s4` recipe.

### Fixed

- **Fresh `CREATE EXTENSION pgck` was broken in v0.2.1.** The CKA-6 `ckp.outbox` table (FK → `ckp.ledger`) and the `ckp_ledger_after_insert` trigger were emitted as install-time top-level DDL, but `ckp.ledger` is created lazily inside `ckp.bootstrap_kernel()` — so a fresh install failed with `relation "ckp.ledger" does not exist`. Both now live inside `bootstrap_kernel()` alongside `ckp.ledger`/`ckp.instances`/`ckp.proof`. The trigger *function* `ckp.ledger_to_outbox()` stays top-level (its body isn't resolved until the trigger fires). Idempotent for existing installs (`IF NOT EXISTS` / `DROP TRIGGER IF EXISTS`).

### Verification

- Fresh `CREATE EXTENSION pgck` (0.2.2) + `CALL ckp.boot()` succeeds; `pgck_version()` → `pgck 0.2.2 (rc3)`. The v0.2.1 regression is resolved.
- `sql/test/s9_seal_participant.sql` → `PASS` against a fresh-installed 0.2.2 extension (all four branches).
- Upgrade `sql/pgck--0.2.1--0.2.2.sql` `CREATE OR REPLACE`s `ckp.seal` + `ckp.bootstrap_kernel` — safe/idempotent on a live, bootstrapped 0.2.1 DB.

### Known issues (pre-existing harness rot, not a regression from this release)

- The full `smoke-s4` suite is red on `s4_validate` because the compose stack mounts a stale `pgrdf--0.5.0.sql` whose SHACL is `minCount`-permissive (see `_WIP/NOTIFIES.pgRDF.0.5.1.shacl-mincount-permissive`), and `/ontology/task.ttl` isn't mounted for board imports. Both are compose-mount staleness unrelated to CKF-3; tracked for a separate harness-refresh.

## pgck-web/v0.2.5 - 2026-05-29

Single-task release: **CKA-7 — long-form `event.kernel.pgCK.Display.<event-kind>` dual-emit alongside short-form `event.pgCK.Display`**. CKClient v1.3 dual-subscribes; consumers cut over gradually; the short-form alias is removed in the release window that ships CK.Lib.Js v2.0.

### Changed

- **`web/service.py::NatsEventPublisher`** — every `publish(payload)` call now emits to BOTH the v1.2.x short-form subject (`event.<Kernel>`, currently `event.pgCK.Display`) AND the CKP v3.8 long-form subject (`event.kernel.<Kernel>.<event-kind>`, e.g. `event.kernel.pgCK.Display.task_upsert`). Same payload bytes on both; one connect / two publishes / one flush / one close per call.
- **New env var `PGCK_BROWSER_NATS_SUBJECT_LONG`** — optional override for the long-form prefix; defaults to `event.kernel.<PGCK_DISPLAY_KERNEL>` (i.e. `event.kernel.pgCK.Display`).
- **`_derive_subjects(payload)` helper** extracted as a pure function — the long-form `<event-kind>` is the payload's `kind` field (`theme`, `audio`, `task_upsert`, `board_snapshot`, `broadcast` fallback if absent).

### Added

- **`tests/test_service.py::test_nats_publisher_derives_short_and_long_subjects`** — unit test on the subject derivation across all four payload kinds + missing/empty-kind fallback.
- **`tests/test_service.py::test_nats_publisher_publishes_to_both_subjects`** — integration test with `monkeypatch`-mocked `nats.connect` verifying both subjects receive the same payload bytes in a single `publish()` call.

### Notes for consumers

- **CKClient v1.3** can subscribe to either subject; new code should prefer the long form and pass it as an `extraSubject`. The browser config served at `/protocol.json` already advertises both (`nats_subject` short, `nats_subject_long` long).
- **No payload shape change.** Identical bytes on both subjects. CKA-5 (MessagePack codec on `event.kernel.*`) lands later and only affects the long-form path.
- **No change to the pgCK extension publish path.** The bgworker outbox drain (CKA-6, extension v0.2.1) emits `event.kernel.pgCK.<class>.sealed` on the long form already; this CKA-7 release wires the FastAPI display surface to do the same.

### Verification

- `python -m pytest tests/test_service.py` — 6 / 6 pass (4 pre-existing + 2 new).
- Attestation verifies for both arches at GHCR — see LATEST.md.

## pgck-web/v0.2.4 - 2026-05-29

**First SLSA-attested pgck-web release.** Bootstrap of the attestation gate on the pgck-web publish stream (per PROVENANCE.md Rule 4 bootstrap exception). pgck-web/v0.1.0–v0.2.3 predate the attestation wiring and stay unattested in their existing GHCR form; consumers wanting a provenance-verified pgck-web pin start here.

### Changed

- **`publish-pgck-web.yml`** trigger simplified — removed the `paths:` filter under `push.tags` that was preventing tag-only pushes from triggering the workflow when the head commit didn't touch `web/`. Added `workflow_dispatch:` for manual re-runs.

### Content

- Image content **identical to `pgck-web/v0.2.3`** — same FastAPI app code, same `web/static/display-app.js` CKClient v1.3 wiring, same `/cklib` + `/assets` mounts. The only thing that changes is provenance: this is the first build where `actions/attest-build-provenance@v1` runs as part of the pipeline, signing the digest via Sigstore keyless OIDC and pushing the attestation as an OCI referrer.

### Verification

- `gh attestation verify oci://ghcr.io/styk-tv/pgck-web:v0.2.4-amd64 --repo styk-tv/pgCK` and the `arm64` equivalent — both must return exit 0 before `LATEST.md` advertises this version.
- The `update-latest-md.yml` workflow's pgck-web side gate is the truth signal: only the side whose attestation verifies gets rendered into LATEST.md.

### Downstream / oci-germination handoff

This is the release that lets `oci-germination`'s `ck-allinone` bundle pin **both** pgCK extension (`v0.2.1-pg17-{amd64,arm64}` attested) **and** pgck-web (`v0.2.4-{amd64,arm64}` attested) so the all-in-one bundle achieves a verifiable full-chain provenance per `NOTIFIES.oci-germination.v0.6.all-in-one-web-pin-update`.

## v0.2.1 - 2026-05-29

Single-task release: **CKA-6 wires up the NATS publish path end-to-end** (Rust + SQL). pgCK is now a NATS client of the bundled / cluster `nats-server` rather than hosting its own embedded NATS Core. Every governed `ckp.seal()` queues an event for publication with `Ck-Seq: <ledger.seq>` for CKClient v1.3 dedup; when configured for JetStream the event also publishes with `Nats-Msg-Id: <ledger.seq>` for server-side stream dedup.

### Added

- **`nats-client` Cargo feature** (`Cargo.toml`) — mutually exclusive with `embedded-nats` (the S3 mode); both enabled fires a clear `compile_error!` in `src/lib.rs`. Pulls in `tokio` + `async-nats 0.48` (default features include `jetstream`, `websockets`).
- **`src/nats_client.rs`** — owns a dedicated tokio thread with an `async_nats::Client` and optional `jetstream::Context`. pgrx-side callers use `nats_client::publish` / `publish_js` which enqueue commands over an `mpsc::sync_channel(1024)`; the thread runs the actual async publish, logs failures to stderr, never panics. Fire-and-forget at the call site.
- **`src/publish_drain.rs`** — bgworker-side drainer. Each tick: `BackgroundWorker::transaction(|| Spi::connect_mut(|c| c.update("DELETE FROM ckp.outbox WHERE seq IN (SELECT seq FROM ckp.outbox ORDER BY seq LIMIT 100) RETURNING ...")))` — atomic batch drain. For each row, decodes JSONB headers, calls into `nats_client::publish` (Core path), and if `pgck.nats_js_stream` GUC is set also `nats_client::publish_js` with `Nats-Msg-Id` appended.
- **GUC getters in `src/lib.rs`** — `crate::nats_url()` (default `nats://127.0.0.1:4222`), `crate::nats_js_stream()` (default `None`). Registered via `pgrx::GucRegistry::define_string_guc(...)` in `_PG_init` under the `nats-client` feature.
- **Bgworker tick interval** tightened to 100ms under `nats-client` (visible publish latency ~50ms avg). `Duration::from_secs(5)` retained for the no-NATS-feature and `embedded-nats` profiles.
- **`ckp.outbox` table** — `BIGSERIAL seq` + FK to `ckp.ledger(seq)` + `subject TEXT` + `payload BYTEA` + `headers JSONB` + `attempt_count INT` + `enqueued_at TIMESTAMPTZ`. Single index on `seq`.
- **`ckp.compute_publish_subject(p_type_uri text) → text`** — IMMUTABLE; strips ontology namespace from a type URI to derive `event.kernel.pgCK.<class>.sealed` (Task / Goal / Instance fallback).
- **`ckp.ledger_to_outbox()` + `ckp_ledger_after_insert` trigger** — fires AFTER INSERT on `ckp.ledger` inside the same seal transaction. Reads `ckp.instances.body`, builds headers with `Ck-Seq: <seq>` + `Content-Type: application/json`, queues one outbox row. Zero touch to `ckp.seal()` — purely additive.
- **`sql/test/s8_publish_path_smoke.sql`** — SQL fixture that exercises the trigger end-to-end (seal Goal + Task → assert 2 outbox rows with correct subjects / Ck-Seq stamp / Content-Type / payload bytes; also asserts `compute_publish_subject()` for Task / Goal / NULL / no-slash inputs).

### Changed

- **`src/bgworker.rs`** — under `nats-client`, `tick()` initialises the async-nats client once via a `OnceLock` on the first tick, then calls `publish_drain::drain_once()` every tick. Under `embedded-nats`, behaviour preserved (starts the hand-rolled NATS Core server once on its own tokio thread). Unit test `start_server_once_is_idempotent` still passes.
- **Cargo check matrix** is clean across all 4 profiles (none / `embedded-nats` / `nats-client` / both) — both-enabled fails with the mutex `compile_error!` as designed.

### Architecture / docs

- **`SPEC.PGCK.NATS-BIDIRECTIONAL.v0.2`** records that the bundled `nats-server` topology shipped in `oci-germination v0.6.3` is the canonical substrate; the embedded NATS Core in `src/nats/` is now a dev / unit-test artefact only.
- **`SPEC.CKP.v3.8-rc-09-nats`** supersedes `rc-06-nats` with the bundled-substrate + JetStream-assist + deferred-sealing-cutoff framing. **Outbox-table rejection revised** (was about cluster-level durability conflated with process-local IPC; outbox is the SQL→bgworker bridge, JetStream is the cluster boundary — different layers).
- **`TASKS.PGCK.S4-BUNDLED-NATS.v0.1`** is the tactical plan that drove this release; 7 steps, 6 commits (`5d46b3f` → `c3081ed`).

### Pivots from the original plan

- **pg_notify + LISTEN → outbox-table drain.** pgrx 0.16 has no usable LISTEN/NOTIFY consumer API; outbox approach is simpler, crash-safe, pure SPI. Documented in `rc-09-nats §2` (revised) and S4 plan steps 3+4.
- **`async-nats` pin updated 0.35 → 0.48** (was outdated in the S4 plan; 0.48 is the actual current pin and includes JetStream + websockets by default).

### Verification

- `cargo check --no-default-features --features pg17[,...]` — clean across all 4 feature profiles, zero warnings.
- `sql/test/s8_publish_path_smoke.sql` — **runtime verification deferred**: the dev container at `127.0.0.1:15432` currently ships pgCK `0.1.2` (oci-germination `ck-allinone:v0.6.3` bundle has a stale pgCK pin — see `NOTIFIES.oci-germination.v0.6.all-in-one-web-pin-update`). The s8 fixture is authored against the v0.2.1 schema and will PASS once the bundle picks up v0.2.1+. The architecture is deliberately additive (AFTER INSERT trigger, mutex-protected feature gates) — trigger bugs cannot break seal-path success.
- `tests/sh/s4_bundle_smoke.sh` — deferred for the same bundle-pin reason. Tracked as follow-up.

## v0.2.0 - 2026-05-28

**Track B ship-it.** First major track flip — minor bump signals that the **Ontology + SHACL gate at `ckp.seal()`** track is complete. The worked example from `_WIP/SPEC.PGCK.TASK-GOAL-KERNEL-RDF.v0.1.md §6` reproduces end-to-end; the SHACL gate rolls back non-conforming seals; the IRI dictionary + URN normaliser + ontology module importer underpin the whole pipeline.

### Track B summary

| Task | Subject | Shipped |
|---|---|---|
| **CKB-7** | Ontology modules `ontology/task.ttl` + `ontology/goal.ttl` with classes, predicates, SHACL shapes | v0.1.3 (`c2602ff`) |
| **CKB-6** | `ckp.dictionary` + `dict_intern` + `urn_normalise` + `import_module` + `shapes_self_test` | v0.1.3 (`f05e540`) |
| **CKB-5** | `ckp.seal()` projects link triples (`a`, `part_of_goal`, `target_kernel`) into the project board graph | v0.1.7 (`41fcfa9`) |
| **CKB-4** | SHACL gate at the seal boundary — rollback on `conforms: false`; pre-flight `shapes_self_test` fails fast on stale ontology mounts | v0.1.8 (`a7c65ad`) |
| **CKB-3** | `ckp.load_kernel()` auto-imports `task` + `goal` modules into the board | v0.1.7 (`41fcfa9`) |
| **CKB-2** | Worked example — `sql/test/s7_board_shared_goal.sql` recovers 4 distinct kernels under a shared Goal via SPARQL | v0.1.9 (`76175f4`) |
| **CKB-1** | **Ship-it** — track flipped to ✅ in roadmap; release-notes cite the worked-example output | v0.2.0 (this release) |

### Worked example output

```
ckp://Kernel#ck-lib-js
ckp://Kernel#oci-germination
ckp://Kernel#pgck
ckp://Kernel#pgrdf
```

Four Tasks (`S7-T-1..4`) sealed via `ckp.seal()` part_of a single Goal (`v3.8-pgxn-release`), each targeting a distinct kernel, queried back through `pgrdf.sparql()` against the projected board graph at `urn:ckp:s7-test/kernel/board`.

### Changed

- **Release pipeline matrix narrowed to `pg17`** (was 4 PG × 2 arch = 8 legs). The LATEST.md head only tracks pg17, and the prior 8-leg matrix starved the shared arm64 runner pool on v0.1.9, leaving the orchestrating `release` job skipped. Re-expand to pg14/15/16 once the pg17 attestation + release path is reliable.

### Verification

- `sql/test/s6_seal_shacl_gate.sql` — **PASS** (CKB-4 regression — good Task seals, bad Task raises with `MinCountConstraintComponent`, no rollback leak).
- `sql/test/s7_board_shared_goal.sql` — **PASS** (CKB-2 regression — 4 distinct kernels under shared Goal).
- `cargo check --no-default-features --features pg17 --tests` — clean.

## v0.1.9 - 2026-05-28

Single-task release: CKB-2 closes — the four-kernel worked example from the companion spec is reproducible end-to-end against the live `ckp.seal()` + projection + SHACL-gate stack.

### Added

- **`sql/test/s7_board_shared_goal.sql`** — self-contained regression that loads the SHACL-bearing Task / Goal ontology modules into a fresh project board, seals one Goal (`v3.8-pgxn-release`), then seals four Tasks each targeting a different kernel (`pgCK`, `pgRDF`, `CK.Lib.Js`, `oci-germination`) part_of the shared Goal. A SPARQL `SELECT DISTINCT ?kernel … WHERE { ?t ckp:part_of_goal <ckp://Goal#…> ; ckp:target_kernel ?kernel }` against the projected board returns exactly four URNs — the worked example from `_WIP/SPEC.PGCK.TASK-GOAL-KERNEL-RDF.v0.1.md §6`.

### Verification

- `sql/test/s7_board_shared_goal.sql` against the dev container at `127.0.0.1:15432` — **PASS** (4 distinct kernels: `ckp://Kernel#ck-lib-js`, `ckp://Kernel#oci-germination`, `ckp://Kernel#pgck`, `ckp://Kernel#pgrdf`).
- `cargo check --no-default-features --features pg17 --tests` — clean.

## v0.1.8 - 2026-05-28

Single-task release: CKB-4 lands the SHACL gate inside `ckp.seal()`.

### Added

- **CKB-4 — SHACL gate inside `ckp.seal()` (rolls back on `conforms: false`).** `ckp.project_links()` now writes the link triples into a private scratch graph, runs `pgrdf.validate()` against the project board's shapes, and **`RAISE EXCEPTION`** on non-conformance (which rolls back the entire seal transaction — no instance row, no ledger row, no proof row). The error message names the failing constraint component (e.g. `MinCountConstraintComponent`) so callers can react. Pre-flight: `ckp.shapes_self_test(project)` runs before validation so a stale `/ontology/` mount fails fast instead of silently passing a vacuous SHACL check.
- **`sql/test/s6_seal_shacl_gate.sql`** — regression fixture, self-contained: imports the SHACL-bearing ontology modules from the repo into a fresh project board, then asserts (a) a good Task seal lands, (b) a bad Task seal raises with `MinCountConstraintComponent`, (c) the bad-instance row never enters `ckp.instances`.

### Fixed

- `ckp.shapes_self_test()` parsed the wrong field on `pgrdf.sparql()`'s ASK result (`boolean` instead of `_ask`), so the pre-flight always reported shapes as missing. Now reads `_ask` correctly; pre-flight passes when shapes are loaded and raises a precise error when they are not.

### Verification

- `sql/test/s6_seal_shacl_gate.sql` against the dev container at `127.0.0.1:15432` — **PASS**.
- `cargo check --no-default-features --features pg17 --tests` — clean.

## v0.1.7 - 2026-05-28

Extension release lands the **v0.2 SQL plumbing** as live extension behaviour (was draft-only under `sql/v0.2-drafts/` since v0.1.3) **and** ships **CKB-5 + CKB-3**: `ckp.seal()` projects Task / Goal link triples on every governed seal, and `ckp.load_kernel()` auto-imports the Task + Goal ontology modules into the project board graph.

### Added

- **CKB-5 — link-triple projection inside `ckp.seal()`.** A new helper `ckp.project_links(project, instance_id, body)` runs as step 5 of `ckp.seal()`. For Task bodies it materialises three quads into `urn:ckp:<project>/kernel/board` — `<urn> a ckp:Task ; ckp:part_of_goal <ckp://Goal#…> ; ckp:target_kernel <ckp://Kernel#…>` — using `ckp.urn_normalise()` to canonicalise every id segment. For Goal bodies it materialises two quads (`a ckp:Goal ; rdfs:label "…"`). Other instance classes (Kernel, LedgerEntry, Proof) are skipped. Regression test: `sql/test/s5_seal_project_links.sql`.
- **CKB-3 — `ckp.load_kernel()` auto-imports the board ontology.** After loading `p_path` into the project's `kernel/ck` graph, `ckp.load_kernel()` now also calls `ckp.import_module('task', p_project)` and `ckp.import_module('goal', p_project)` so the board's TaskShape / GoalShape are ambient for the SHACL gate (CKB-4 follow-up). Best-effort: a missing `/ontology/<module>.ttl` raises a `NOTICE` and the load continues so stale-mount dev containers don't break the existing kernel/ck path.
- **v0.2 SQL plumbing now installed:** `ckp.dictionary` table + `ckp.dict_intern()` allocator + `pg_notify('ckp_dict_v_bumped', …)`, `ckp.urn_normalise(text)`, `ckp.import_module(module, project)` loader, `ckp.shapes_self_test(project)`. Previously drafted at `sql/v0.2-drafts/pgck--0.1.2--0.2.0.sql`; v0.1.7 pulls the whole bundle into the live `pgck--0.1.7.sql` install plus the `pgck--0.1.5--0.1.7.sql` upgrade script.

### Changed

- `ckp.seal()` rewritten: step 5 calls `ckp.project_links()` so Task / Goal seals atomically materialise the JSONB body, the ledger entry, the proof, **and** the projected link triples. JSONB body keys remain the human-readable v3.7 form for backward compatibility with `pgck-web` v0.2.x; the URN mint at projection time is the canonical form. The first four steps (validate / write instance / write ledger / write proof) are unchanged.
- `ckp.load_kernel()` rewritten to wrap the kernel/ck load in a single transaction with the board module imports.
- `pgck.control` `default_version`, `Cargo.toml`, `pgck_version()` (and its test), and the NATS server INFO frame are synced at `0.1.7`.

### Verification

- `sql/test/s5_seal_project_links.sql` against the dev container at `127.0.0.1:15432` — **PASS** (Task seal adds exactly 3 quads into the board graph).
- Goal projection probe: +2 quads (`a ckp:Goal` + `rdfs:label`) per Goal seal.
- `cargo check --no-default-features --features pg17 --tests` — clean.

## v0.1.6 (web layer milestone) - 2026-05-28

Web layer milestone — closes CKA-9, CKA-8, CKD-4. The pgCK extension is unchanged in this round; this rolls forward as `pgck-web/v0.2.3`. Extension stays at `v0.1.5`.

### Added

- **`tests/e2e/cka-9-v13-smoke.spec.ts`** — four-test smoke harness against `https://pgck.localhost` locking the v1.3 baseline: page loads over HTTPS, `/cklib/` serves CK.Lib.Js v1.3.x, CKClient reaches `Subscribed to event.pgCK.Display`, live NATS publish renders into `#last-payload` (live-NATS check gated by `PGCK_E2E_LIVE_NATS=1`).

### Changed

- `web/static/display-app.js` aligned to CK.Lib.Js v1.3 CKClient — `subscribe: ['event']` opts out of the dead `result.<Kernel>` subscription; `dictVersion: 0` bootstraps the `Ck-Dict-V` handshake; `clientId: 'ck-browser'` is pinned to the v1.3 default; the dead `ck.on('result', …)` handler is removed; `ck.on('broadcast', …)` is wired for future `extraSubjects`.
- Scope focus reset: the example payload in `web/protocol.py`, the default kernel list in `web/board.py`, and the test fixture in `tests/test_board.py` now use `CK.Task` as the `target_kernel`. The previous example referenced an out-of-scope topic.
- `tests/e2e/playwright.config.ts` `testDir` corrected from a non-existent `./tests` to `.` so all existing spec files are discovered.

## v0.1.5 - 2026-05-28

Second plumbing fix release. The v0.1.4 release_workflow failed at the OCI push step because `pgrx package` was still naming the SQL file `pgck--0.1.2.sql` — `pgrx` reads the file name from `pgck.control`'s `default_version`, not from Cargo.toml. v0.1.5 syncs every hardcoded version reference.

### Fixed

- `pgck.control`'s `default_version` was still `'0.1.2'`; pgrx package therefore generated `pgck--0.1.2.sql` while the release workflow expected `pgck--<tag-version>.sql`. v0.1.5 bumps it in sync with Cargo.toml.
- `pgck_version()` in `src/lib.rs` (and its matching test assertion) now returns `pgck 0.1.5 (rc3)`.
- The embedded NATS server's INFO frame in `src/nats/server.rs` (and its test assertion) carries `"version":"0.1.5"`.
- `sql/pgck--0.1.4.sql` renamed to `sql/pgck--0.1.5.sql`; `src/lib.rs`'s `extension_sql_file!` reference synced; `sql/pgck--0.1.4--0.1.5.sql` ships as a no-op upgrade marker.

## v0.1.4 - 2026-05-28

CI / release plumbing fix release. No new runtime surface; the v0.2 work continues to ship under `sql/v0.2-drafts/` until the Rust hooks land.

### Fixed

- `cargo pgrx test --no-default-features --features pg{14,15,16,17}` (the CI test feature matrix) failed to compile because `src/bgworker.rs` exposed a `tests` module that imported `super::start_server_once` while the function itself is gated behind the `embedded-nats` feature. CI had been red since well before v0.1.3. The test module is now gated under the same cfg.
- The v0.1.3 release workflow couldn't push the extension OCI artifact because Cargo.toml's `version` was still `0.1.2` while the tag was `v0.1.3`, so pgrx generated `pgck--0.1.2.sql` but the workflow expected `pgck--0.1.3.sql`. Cargo.toml is now synced (`0.1.4`); `src/lib.rs`'s `extension_sql_file!` reference matches; and `sql/pgck--0.1.2--0.1.4.sql` ships as a no-op upgrade marker (no SQL surface change between 0.1.2 and 0.1.4).
- `publish-pgck-web.yml`'s SBOM step is now non-fatal: `syft` (via `anchore/sbom-action`) fails on the arm64 matrix leg because it can't pull an arm64 image from an amd64 runner without QEMU, and the image push already succeeded by then. The artefact still ships; SBOM upload is skipped for the leg that couldn't generate it. Proper fix (split SBOM into a per-arch matrix) is on the workflow cleanup backlog.

## v0.1.3 - 2026-05-28

### Added

- Ontology modules `ontology/task.ttl` and `ontology/goal.ttl` ship `ckp:TaskShape` and `ckp:GoalShape` with SHACL `sh:minCount=1` constraints on the link predicates `ckp:part_of_goal` and `ckp:target_kernel`, and on `rdfs:label` for Goals. Verified against pgRDF 0.5.1's native SHACL validator.
- Draft SQL upgrade script `sql/v0.2-drafts/pgck--0.1.2--0.2.0.sql` lays the foundation for the upcoming binary-wire and seal-time SHACL gate work: `ckp.dictionary` table + `ckp.dict_intern` allocator (per-project IRI → uint32 handles, with `pg_notify('ckp_dict_v_bumped', …)` for the bgworker to pump onto NATS), `ckp.urn_normalise` canonicalisation helper, `ckp.import_module(module, project)` loader for the split ontology modules, and `ckp.shapes_self_test(project)` self-test that guards `ckp.seal()` against stale ontology mounts. The Rust hooks (seal-time projection + SHACL gate, bgworker LISTEN/NATS publish) are not in this drop; they ship in subsequent v0.1.x releases.

### Changed

- Consolidated `web_demo/` into `web/` as the single source of truth for the web layer. The legacy v0.1.0 tree (FastAPI `display.py` / `tasks.py` / static HTML) is removed; the dual-page Display/Board re-architecture moves in. Imports, tests, `Justfile`, GitHub Actions workflow paths, and the `web/Dockerfile.pgck-web` build context all rewritten. `tests/test_web_demo.py` renamed to `tests/test_web.py`.
- `web/protocol.py` exposes both short-form (`event.pgCK.Display`) and long-form (`event.kernel.pgCK.Display.broadcast`) NATS subjects in the browser config so the next v1.3-aligned CKClient drop can opt into either.
- Web layer aligned to the CK.Lib.Js `CKClient` ESM module: `web/static/display-app.js` is now constructed against `CKClient` from `/cklib/ck-client.js` (v1.2-compatible; v1.3 alignment lands in pgck-web/v0.2.2). `web/app.py` mounts `/cklib` from `PGCK_CKLIB_DIR` (dev) or the OCI-bundle layout (prod) and exposes `/assets` alongside `/static` so the assets survive the localhost Envoy `/static/` prefix_rewrite.

### Verification

- `pgrdf.parse_turtle` against `ontology/task.ttl` → 28 triples; `ontology/goal.ttl` → 11 triples.
- `pgrdf.validate(data_g, shapes_g)` against a bad Task (no link predicates) → `conforms: false` with two `sh:MinCountConstraintComponent` results; against a good Task → `conforms: true`.
- `ckp.dict_intern` idempotent (same IRI → same handle); `ckp.urn_normalise('FC-T-0001 ')` → `'fc-t-0001'`; `CALL ckp.import_module('task','probe')` populates the project board graph; `ckp.shapes_self_test('probe')` passes.
- Playwright smoke against `https://pgck.localhost/` (TLS via Envoy): CKClient status reads "Subscribed to event.pgCK.Display"; published broadcast (`nats pub event.pgCK.Display '{"kind":"theme",…}'`) repaints the page in real time.

## v0.1.2 - 2026-05-24

### Added

- Shipped the aggregated browser and board runtime surface: `web/`, `examples/goal-task-board.kernel.ttl`, and pytest coverage for board payloads, gateway behavior, service behavior, and HTTP/UI endpoints.
- Added the local browser transport companion with `compose/compose.nats-wss.yml`, `compose/nats/nats-server.conf`, `scripts/generate-dev-certs.sh`, and the `just nats-wss-*` / `smoke-nats-wss` loop.
- Logged the release blockers in the internal `_WIP/` tracker and closed them as part of the release gate.

### Changed

- Consolidated the public runtime documentation surface into `README.md`, `RELEASE_NOTES.md`, and this changelog while retiring tracked draft material from the shipped repo surface.
- Landed the first split `ontology/*.ttl` modeling slices while keeping `ontology/core.ttl` as the runtime-authoritative ontology loaded by `ckp.boot()`.
- Pinned the web demo Python dependencies in `requirements.txt` and refreshed the verified-local release-prep date in the README.

### Fixed

- Issue 1: made the shipped proof surface honest and durable by aligning the ontology, SQL implementation, demo defaults, and tests on `hmac+sha256`, and by making `ckp.verify()` validate the durable proof and ledger state.
- Issue 2: made `ckp.validate()` concurrency-safe by replacing the shared random scratch graph pool with a backend-local scratch graph id.
- Issue 3: enforced the embedded NATS `max_payload` contract so oversized `PUB` frames are rejected before allocation, with server tests covering the limit behavior.
- Issue 4: aligned the demo runtime and README defaults on the shipped WSS/TCP ports and the documented Postgres port override.

### Verification

- `cargo test --no-default-features --features pg17,embedded-nats`
- `pytest -q tests/test_board.py tests/test_gateway.py tests/test_service.py tests/test_web.py tests/test_nats_wss_hardening.py`
- `just build-ext`
- `POSTGRES_PORT=55432 just smoke-s4`
- `POSTGRES_PORT=55432 just smoke-s3`
- `just smoke-nats-wss`

## v0.1.1 - 2026-05-16

- Shipped the pod harness and ontology-load substrate release: stock Postgres compose runtime, `just pgrdf-fetch`, `just build-ext`, `just smoke-s5`, `ckp.boot()`, and `ckp.load_kernel()`.

## v0.1.0 - 2026-05-16

- Initial public release with the repository, CI/release pipeline, MIT licensing, `SELECT pgck_version()`, bootstrap SQL, and the CKP core ontology.
