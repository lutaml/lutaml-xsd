# TODO.conformance — measured validation conformance (W3C XSD Test Suite)

Goal: conformance is a number, not a feeling. Vendor the W3C XML Schema
test-suite categories, build the harness, publish the pass-rate, grow it.

## Baseline (2026-10-23, 22 cases / 47 checks, full pass)

Corpus: 22 case classes under `spec/conformance/cases/`, modelled on the
W3C XML Schema Test Suite category taxonomy — self-authored because the
canonical 2007 suite distribution is no longer served from w3.org (owner
can vendor a tarball later; provenance README goes with it).

Current (2026-10-25): 23 cases / 49 checks —

| mode | pass-rate |
|---|---|
| engine (Moxml::XSD tier-1, leptris 1.9.380.2) | 39/44 (88.6%, 2 cases unsupported) |
| pipeline (ValidationJob + wired rule engine) | 49/49 (100.0%) |

The pipeline now passes every check in the corpus (locked in by a
runner spec). The engine trails on the four documented below. The
engine's former xsi:type derivation FALSE POSITIVE is fixed in
leptris 1.9.380.2 (moxml#433 closed).

History: 2026-10-20 baseline 20/25 (80.0%) with pipeline == engine
(empty `RuleRegistry`, mismatched rule signatures); 2026-10-21 wiring
baseline 34/39 (87.2%); gap rules 37/39 (94.9%); anyAttribute 40/42
(95.2%); keyref activation via lutaml-model 0.8.121 → 41/42 (97.6%);
lutaml-model 0.8.123 (complexType/extension anyAttribute mappings) +
leptris 1.9.380.2 → 42/42 (100.0%); xs:group expansion in the content
and occurrence walks grew the corpus to 45 checks → 45/45 (100.0%);
abstract-element usage checking → 47/47 (100.0%); wildcard-alternative
choice counting + builtin-memberType union answers via engine-context
wiring (union-simple had regressed to a false positive on main) →
49/49 (100.0%).

Remaining engine-mode gaps (tracked, moxml/leptris-side):

- strict `xs:any` and `xs:anyAttribute` under-detection
  (`invalid-undeclared` instances validate) — documented lax posture
- `xsi:nil` on non-nillable elements accepted
- `namespaces-qualified`: wrong-namespace root accepted (engine
  root-matching skips it; the pipeline's root check catches it)

## Harness

- [x] Conformance corpus under `spec/conformance/cases/` (directory
      convention: schema.xsd + valid-*.xml + invalid-*.xml)
- [x] `Lutaml::Xsd::Conformance::Runner`: discovery, per-mode
      classification, pass-rate report (engine + production pipeline)
- [x] `rake conformance` → prints report and writes
      `tmp/conformance_report.md`
- [x] Deliverable doc: `docs/CONFORMANCE.adoc` (methodology, baseline,
      gap register pointer, how to add cases)
- [ ] Vendor a real W3C XSD TS subset — DEFERRED: upstream distribution
      URLs are dead as of 2026-10-20; the owner supplies the corpus
      tarball and a provenance/license README is added with it
- [ ] Harness run against the rule engine with registries explicitly
      populated — DEFERRED: subsumed by the rule-registry wiring design
      below

## Rule-engine wiring (done 2026-10-21)

- [x] Design note: `docs/superpowers/specs/2026-10-21-rule-engine-wiring-design.md`
- [x] Element-scoped dispatch contract: `ValidationRule#schema_argument`
      (defaults to the resolved declaration; occurrence rule returns the
      content-model particle) and `runs_without_schema?`
- [x] `SchemaDefinitionResolver`: top-level + inline element index with
      namespace matching and named-type resolution
- [x] `RuleRegistry.default(config)`: production rule set, feature-gated;
      shared by `Validator` and the conformance harness
- [x] Rules resolve `type="prefix:Name"` references via the repository
- [x] Substitution groups: content-model and occurrence matching are
      substitution-aware (substitution case now passes in pipeline mode)
- [x] Facet-collection handling fixed (empty arrays were treated as
      present facets; `XmlAttribute` namespace ported to `.uri`)
- [x] Integration specs prove rule findings fire with the engine phase
      disabled (ordering, missing content) and valid instances stay clean

## Rule-engine depth (remaining)

- [x] Identity constraints: `key`, `keyref`, `unique` —
      `IdentityConstraintsRule` (selector/field XPath evaluation,
      duplicate detection, keyref resolution); dangling-keyref detection
      active since lutaml-model 0.8.121 (lutaml-model#990)
- [x] Wildcards: `any` namespace constraints (##any/##other/##local/
      ##targetNamespace/lists) + `processContents` strict declaration
      checking in the content-model walk; `anyAttribute` honors namespace
      constraints and strict checking on every shape — attributeGroup and
      restriction always, complexType-level and extension shapes since
      lutaml-model 0.8.123 maps them (lutaml-model#995); the capability
      probe keeps older models on pre-wildcard behavior
- [x] `xsi:nil` (nillable + empty-content checks) and `xsi:type`
      resolution (unknown-type rejection; content walk follows the
      override); the engine's valid-derived false positive is fixed in
      leptris 1.9.380.2 (moxml#433)
- [x] Particle checking: UPA detection (2026-10-22) —
      `UniqueParticleAttribution` schema-side checker: first-set
      computation over sequence/choice/all with wildcard/element
      overlap, choice-alternative and sequence-junction conflict rules,
      container occurrence folding. Standalone API
      (`findings` → upa_violation findings); zero findings on the
      conformance corpus schemas (no false positives). Depth (2026-10-22):
      xs:group references expand to the referenced declaration
      (cycle-guarded), and element first-sets include substitution-group
      members — head/member junctions report per XSD 1.0 while required
      head/member sequences stay deterministic. Wired into
      `ValidationJob` as an opt-out `validate_upa` phase: schema
      findings surface as warnings and never flip instance validity.
      Also fixed the occurrence rule's choice counting: one instance
      element matching duplicate alternatives counts once, not once
      per alternative
- [x] XSD 1.1 constructs behind a version flag — DONE (#269): version
      layer (`validation.schema_version`, 1.0 default), 1.1 relaxations
      and the new constructs (assertions, CTA, open content, override,
      negative wildcards, vc:) with the 1.1 W3C slice measured
      (26248/26271 = 99.91%)

## Official W3C suite (2026-10-23)

The official suite (w3c/xsdtests, W3C Document License, fetched at a
pinned commit) is measured via `rake conformance:w3c`:

| mode | pass-rate |
|---|---|
| pipeline | 4669/4696 (99.43%) under the XSD 1.0 expectation — the non-contested set fully green; the 27 remaining are contested (see the policy statement below) |

(2026-11-02, bundled-stack measurement with the escape,
hint-following, pattern-alternative, identity-crash, engine-set,
engine-refresh, IC value-space, IC field-resolution, facade-silence,
regex-semantics, redefine-refresh, gmonth-refresh, digit-vintage,
stgh-refresh, group-ref, attribute-group-redefine,
notation-length and ref-namespace rounds; moxml
0.6.2 (gemspec floor `~> 0.6.0` per the owner — the 0.6 line drops
the Opal surface), lutaml-model
0.8.157 (gemspec floor `~> 0.8.156` per the owner; the lockfile is
no longer committed — measurements resolve fresh), engine leptris
1.9.402.0. The 1.9.402/0.6.2/0.8.157 ride costs 8 net: engine
fixed+EMPTY content regressions (9 cases, filed leptris-rs#25 —
empty content satisfies the fixed facet per §3.12.2/§4.3.1.2),
reU6 we-accept, MINUS two drift fixes (RegexTest_234, stE063).)
Same-stack comparison: 1.2.43
baseline 3961 (84.3%) → 4039 (86.0%) → 4090 (87.1%) → 4360 (92.8%,
lockfile refresh) → 4411 (93.9%) → 4430 (94.3%) → 4435 (94.4%) →
4436 (94.5%) → 4439 (94.5%) → 4454 (94.9%) → 4495 (95.7%) → 4524
(96.3%) → 4534 (96.6%) → 4540 (96.7%) → 4542 (96.7%) → 4546 (96.8%)
→ 4557 (97.0%) → 4565 (97.2%) → 4569 (97.3%) → 4562 (drift raw) →
4563 (97.17%, ref-namespace round) → 4573 (97.38%, group-content
round) → 4578 (97.49%, attribute-prohibition round) → 4585 (97.64%,
multi-document round) → 4588 (97.7%, type-binding round) → 4592 (97.79%, model-161 ride) → 4611 (98.19%, engine-406 ride) → 4613 (98.23%, temporal-enumeration round) → 4614 (98.25%, simple-type-children round) → 4617 (98.32%, ic-ancestor-scope round) → 4637 (parent-context rounds + chameleon round 1.2.109) → 4637 (nested-type-candidates round, 1.2.110) → 4637 (redefine-cycle round, 1.2.111) → 4644 measured (98.96% of measured, train-adoption round: moxml 0.6.6 + leptris 1.9.418.0) → 4649 (98.91%, quadratic-dispatch round — first FULL-denominator measure, the 5 reZ budget exclusions retired) → 4658 (99.19%, remainder-classification round — first measure above 99) → 4664 (99.32%, ride-419 round) → 4671 (99.47%, ride-420 round — the non-contested set fully green) → 4669 (99.43%, xsd-1.1-harness round — two first-expected order bugs corrected, the false passes reclassified), +708 net over the 1.2.43 baseline. The escapes round (PR #197 — \d→\p{Nd},
\w/\W/\s to their XSD value spaces) collapses Regex 120→69;
same-step pattern facets now behave as alternatives and
whitespace-only text reaches the facets intact (PR #200), Regex
69→59; the REGEX-SEMANTICS round (PR #208) takes \w/\W to their
Appendix F complements (\w = [^\p{P}\p{Z}\p{C}]), adds the \I/\C
complements, carries the Unicode-3.1 legacy Nd set in \d
(U+1369-U+1371, bugzilla 13607) and roots out the unescaped-hyphen
Ruby warning — Regex 59→30. The identity-field xsi:type lookup no
longer crashes when the instance has no override (PR #201) — an
earlier interim 93.9% register had counted that crash as 94 extra
IdentityConstraint failures. The engine compiles file-backed schemas
as a SCHEMA SET (Context#xsd_set, moxml#487 — PR #203), so
cross-document components (substitution members above all) are
visible to the engine; fixed content is checked on type-less and
complex-typed elements and an undeclared root with a resolvable
xsi:type is assessed instead of rejected (isDefault070/077, addB187).
The engine refresh (leptris 1.9.394.0) adds attMa003/004; the
strict-wildcard/attribute admission gap now points at MOXML's facade
SchemaRules re-check (single-document source), filed moxml#510 — the
raw engine admits these documents since leptris#1920, but the facade
finding still fires and even regressed ctE019 on the refresh.
Identity fields compare in their VALUE-SPACE FAMILIES (PR #205) and
the engine's lexical-only duplicate findings for constraints the Ruby
rule evaluated clean are arbitrated out. The IC FIELD-RESOLUTION
round (PR #206) closes 15 more: absent attribute fields now consult
the declaration's fixed/default supply (idF016/017), selector/field
steps resolve in the constraint's namespace governance — unprefixed
element steps match the TARGET namespace (idH020/021), @ns:* wildcard
attribute fields select through the Moxml attribute API because the
engine xpath answers empty for namespace-uri() on attribute nodes
(idL049/idL102), global elements' INLINE complexTypes are form-indexed
(idG027/idH025/030/031), resolve_type(nil) no longer crashes
(idH023), and an out-of-scope (prefixed, other-namespace) field leaves
a KEY row uncontributed instead of incomplete (idG029). Production
hint-following (PR #196, instance_base:) makes multi-document
instances validate fully. The FACADE-SILENCE round: moxml 0.5.177
(its #513) makes the strict re-check silent on composed schemas —
41 cases flip at once (Wildcards 26→3, Schema 23→14, ComplexType
10→4), zero regressions; two shapes still carry findings on composed
schemas (ctE019 attribute re-check, addB116 substitution-member
admission — evidence commented on moxml#510). The dominant remainder
is now the redefine self-extension engine defect (idF025/030/034,
idG019/028, idG024 — leptris#1926, 6 cases), singleton IC corners
(idK012, idZ008/010/011/012/015) and the Regex 59 engine-dialect
corners.

## Suite caveats — what the denominator does and does not contain
(read before "fixing" any remaining failure; 2026-10-31 audit)

- **Denominator**: the pinned suite carries 4755 instance tests; the
  harness measures 4696. The 59 excluded come from testGroups with no
  resolvable schemaTest (schema-less: addB155–addB169, attMd001–011,
  stZ058–066, schA2–A8, ctZ011_a, elemZ017/elemZ033b,
  particlesZ025/026). The pass-rate is over the runnable set, stated
  as x/4696.
- **Contested tests (never chase these)**: 17 instance tests carry TWO
  contradictory `<expected>` entries (Unicode-version dependent; the
  harness takes the FIRST) and 32 more are flagged status="queried" in
  the suite meta. 49 of these live in the excluded schema-less set.
  The remainder that ARE measured (19 today: the reJ class — bugzilla
  4113, where the suite's expectation contradicts the Unicode 3.1
  tables XSD 1.0 cites; gMonth002/004 `--MM--` spellings — leptris
  #1936, FIXED engine-side 1.9.398; reS38/reS17 `\d` vintage —
  leptris #1936, FIXED engine-side 1.9.399; reT51 `\D` vintage —
  leptris #1936 open; addB188, double018_1956, particlesZ001 version
  skew;
  gMonth_pattern001_1274.v — bugzilla 6901 queried 2009 then
  accepted-invalid 2012, but the pattern `--[0-9]{2}--` trivially
  matches the instance `--03--`, so our verdict follows the queried
  reading since the gMonth errata fix) currently FAIL, and our
  verdicts agree with the DISPUTED or Unicode-6 reading. These are
  highlighted, not chased: changing our code to satisfy the first
  expectation would codify a suite mistake.

  **Policy statement — INTENTIONALLY NOT IMPLEMENTED**: the
  contested readings are a deliberate scope decision, not
  outstanding debt. Where the suite meta itself records the
  dispute (contradictory `<expected>` entries, `status="queried"`,
  bugzilla references, version-dependent annotations such as the
  Michael Kay xsdtests#12 modifications), this implementation
  takes the XSD 1.0 REC reading and DOES NOT implement the
  alternative. Any change here requires an owner decision that
  names the specific case and the reading to switch to — an
  engine or dependency update that flips one of these cases
  without such a decision is treated as upstream drift, reported
  to the filer, and the case returns to this list.
- **Cap-inert exposure**: the moxml#514 fix (engine cap silent at
  validation) removed a COINCIDENTAL rejection — particlesA013.i was
  passing only because the engine's cap error rejected it; the Ruby
  content rules miss its actual violation (a Particles
  under-detection now in the work queue).
- **Batch crosstalk**: measures run 50 cases per process and suite
  enumeration order is unstable; a handful of cases (the
  NOTATION-length class, idG011/012) pass in isolation and flake in
  batches (a raise in batch context is counted as a failure). A
  single-case probe is the honest verdict for any disputed member;
  per-run ±few-case jitter is crosstalk noise, not code movement.

## Upstream defect inventory (all remaining engine-bound classes)

| Class | Cases | Filed |
|---|---|---|
| Fixed-empty bare elements FIXED in 1.9.403; CHILD-element leg still flagged (isDefault005/006/025/026/060_1) | 5 | leptris-rs#35 (sub 1; #25 comment) |
| mixed="true" on a particle-less complexType rejects text (ctA033/ctA035) | 2 | leptris-rs#35 (sub 2) |
| xs:redefine composition compiles to an EMPTY content model (idF025/033/034, idG018/019/027/028) | 7 | leptris-rs#35 (sub 3) |
| Default-supplied content on an empty list-typed element (stZ072) | 1 | leptris-rs#35 (sub 4) |
| Fixed+empty ROOT-content legs (stE050, stE055) — survivors of the #25/#35 wave | 2 | leptris-rs#45 |
| Substitution member bound to a same-name local of another type (elemZ020) — survivor of #29 | 1 | leptris-rs#46 |
| Parsed schemas discard xmlns prefix maps — qualified QName resolution impossible (particlesQ032 class) | 1+ | lutaml-model#1131 |
| Fixed + empty ATTRIBUTE values still rejected — the #25 attribute leg (addB104, attO006) | 2 | leptris-rs#36 |
| Content model enforced on NILLED elements (QFE1700g2, particlesIa002) | 2 | leptris-rs#26 |
| dateTime enumeration rejects timezone-equal forms (dateTime_enumeration005a/b) | 2 | leptris-rs#27 |
| "-0" rejected against nonNegativeInteger (errE002) | 1 | leptris-rs#28 |
| xsi:type override / substitution-member type binding false rejects (elemZ002, elemZ020) | 2 | leptris-rs#29 |
| Built-in lexical tables (char-reference shapes reZ003v/004v/005v/006v/006i, reK88; \D vintage reT51) | 7 | leptris/leptris#1936 (+ case-list comment) |
| Facade strict re-check on composed schemas — attributes (attgD class 11, attJ018), composed type binding (schF1/G2/P2), substitution straggler (addB114) — REMAINING after the #510 closure | 15 | moxml#522 (+#510 closed) |
| Unresolvable include/import/redefine schemaLocation raises at parse instead of warning (anyURI_a001/a002, schD7, schG8) | 4 | lutaml-model#1087 |
| Automaton size cap surfaces as an instance error instead of engine-inert silence | 0 — FIXED in leptris 1.9.398 | moxml#514 (follow-up to #473) |
| Redefine self-extension drops the extension content model | 0 — FIXED in leptris 1.9.396 | leptris#1926 (closed) |
| Ruby-side under-detections and false rejects (Regex dialect 18 — reJ/reS/reDH disputed families excluded; DataTypes corners duration028-030/dateTime013/gMonthDay006/dtZ86723; IC idK/idZ singletons; SimpleType stZ; Wildcards wildZ013; Group/Particles stragglers; Schema schT/D10/F2/errC007; Q032 chameleon import; particlesA013/A002/Ie004/Ig003/Ob012/015/Z001; mgO006/034; attF001/attJ002/003/attLa005; isDefault079) | ~55 | OURS — the remaining Ruby work queue |

Engine-attribution census (2026-11-03): of the 123 current failures, 50 carry engine findings (all attributed above), 73 are Ruby-side.

Suite history (same-stack where known): 71.8% baseline → 83.5%
(pre-NFA) → 83.6% (NFA + guard, 1.2.41) → 84.3% (#180) → 86.0%
(#181+#182) → 87.1% (#183–#186) → 92.8% (lockfile refresh:
moxml 0.5.170 + lutaml-model 0.8.147) → 93.9% (escape + hint rounds)
→ 94.3% (#200/#201 pattern alternatives and IC crash) → 94.4%
(#203 engine schema-set + fixed-content/root rounds) → 94.5%
(engine refresh leptris 1.9.394.0; IC value-space round PR #205,
4439) → 94.9% (IC field-resolution round PR #206, 4454) → 95.7%
(facade-silence dep refresh, moxml 0.5.177, 4495) → 96.3% (regex
semantics round PR #208, 4524) → 96.6% (redefine refresh, leptris
1.9.396/1.9.397, 4534) → 96.8% (stG/stH refresh, leptris 1.9.401,
4546) → 97.0% (group-ref round PR #217, 4557). Failure
concentration (the work queue, largest first):

- `Regex_w3c` (131) — decomposed by error source (2026-10-25): the
  bulk carry the ENGINE's rejection (leptris XSD-regex dialect lacks
  `\p{Is...}` block escapes and friends, so valid documents are
  false-positived engine-only) — moxml/leptris-side, tracked via the
  moxml issue queue; a pipeline-side minority remains: unescaped `-`
  runs inside classes, exotic `\p` category sets, surrogate-pair
  ranges. `XsdRegex` itself now translates top-level block escapes and
  normalizes block names (hyphen/digit boundaries, upper-run splits,
  Unicode-renamed blocks)
- `DataTypes_w3c` (84) + `SimpleType_w3c` (30) —
  list/union/range facets IMPLEMENTED (2026-10-24); temporal facet
  comparisons IMPLEMENTED (2026-10-25, PR #139): duration orders by
  (months, seconds) per Appendix E, date/time family via DateTime —
  temporal cases 231/270 (85.6%). Remaining corners: typed enumeration
  comparison, gYearMonth edge parsing, duration+pattern combinations
- `IdentityConstraint_w3c` (38) — selector/field depth; multi-field
tuple keys, node-set field violations and absent-field rows handled, cross-element
  scopes
- `Particles_w3c` (24, was 261 at the 76.4% cut) + `Element_w3c` (31)
  + `ComplexType_w3c` (26) — element form defaults, ref particles,
  nested imports, choice occurrence bounds, block= enforcement
  (element- AND type-level block against direct-derivation overrides),
  choice alternatives of any particle kind (choice(sequence(a)) no
  longer counts zero alternatives), global-declaration namespace
  governance (a global element governs qualified use only — an
  unqualified instance child is wildcard territory, not a mismatch),
  ref's minOccurs/maxOccurs governs the expanded container, and a bounded group SEQUENCE
  repeats as a unit), xsi:type
  derivation VALIDITY (an override must be validly derived from the
  declared type — lists/unions derive from anySimpleType, not their
  item types) and schema-level blockDefault (the schema-wide default
  block applies to declarations without an explicit block) are in;
  remaining is composition depth. Rule crashes on xs:all containers
  fixed (typed collect_particles, empty-all semantics, particle_name
  dispatch) — these had been poisoning run-to-run measurements
- `ModelGroups_w3c` (18, was 47) — base-type attributes flow into
  derived types through extension AND restriction (a restriction
  narrows but cannot drop attributes, XSD 1.0 §3.4.2); the mgB/mgF
  rule_execution crashes (xs:annotation leaking into particle lists
  via resolved_element_order) are fixed
- remaining (2026-10-31, bundled-stack complete measurement with the
  escape + hint-following + pattern-alternative + identity-crash +
  engine-set + engine-refresh + IC value-space + IC field-resolution
  + facade-silence + regex-semantics + redefine-refresh rounds,
  4534/4696 = 96.6%):
  Regex (28 — ALL engine-bound: the whole remainder carries a leptris
  verdict; the Ruby \d legacy-Nd fix cannot flip the reS/reT class
  while the engine's own \d keeps the ASCII vintage — leptris#1936),
  Schema (13 — remaining composed-schema shapes on moxml#510:
  addB116-class substitution admission + schA1-class same-root
  multi-document crosstalk; the ctE019 attribute re-check FIXED in
  leptris 1.9.395), DataTypes (17), Particles (18), Group (19),
  AttributeGroup (17), SimpleType (6 — the stG/stH list-lexical
  class FIXED in leptris 1.9.400/1.9.401; remainder is reZ-adjacent),
  Attribute (10), Additional
  (7), IdentityConstraint (6 — idK012/idZ008/010/011/012/015
  singleton corners: cross-namespace keyrefs, IDREF defaults,
  complexContent constraint location — the redefine class FIXED in
  leptris 1.9.396), ComplexType (3), Element (4), Wildcards (3),
  Errata10 (2), ModelGroups (2), Notations (1). Production
  xsi:schemaLocation hint-following SHIPPED (PR #196, instance_base:)
- REDEFINE REFRESH ROUND (2026-10-31): lockfile moxml 0.5.177 →
  0.5.178, lutaml-model 0.8.148 → 0.8.149, leptris 1.9.394.0 →
  1.9.397.0 — the train carried OUR filings: leptris 1.9.395 fixes
  the ctE019 chameleon-include attribute re-check (moxml#510
  straggler), 1.9.396 fixes the xs:redefine dropped bodies
  (leptris#1926 — all six IC cases flip). +10 cases, zero
  regressions. Still open upstream: leptris#1936 (lexical tables —
  gMonth/reZ/stG classes unchanged), moxml#514 (automaton cap as
  error — particlesA/Jb unchanged), moxml#510 stragglers (addB116
  substitution admission).
- GMONTH REFRESH ROUND (2026-10-31): lockfile leptris 1.9.397.0 →
  1.9.398.0, lutaml-model 0.8.149 → 0.8.151 (yeptris 0.6.52 ride;
  moxml STAYS 0.5.178 — the 0.6.0 line is breaking (Opal removal) and
  the gemspec floor `~> 0.5.147` excludes it; a floor bump is an
  OWNER DECISION and has no semantic gain for us). The train carried
  two more of OUR filings: leptris#1936's gMonth leg (both spellings
  validate — gMonth002/004 flip) and moxml#514 (the automaton cap is
  inert at instance validation — particlesA014/A015/Jb003 flip).
  +8 cases, 2 flips documented not chased: gMonth_pattern001_1274.v
  (bugzilla 6901 — see caveats) and particlesA013.i (cap-inert
  exposed a Particles under-detection). Suite 4540/4696 (96.7%).
- DIGIT-VINTAGE ROUND (2026-11-01): lockfile leptris 1.9.398.0 →
  1.9.399.0, lutaml-model 0.8.151 → 0.8.154 (perf) — the train
  carried the \\d leg of leptris#1936 (the Unicode-3.1 legacy Nd set
  joins the engine's digit class; the complement inherits it) —
  reS38/reS17 flip, matching our own legacy-Nd translation from PR
  #208. Regex 30→28; suite 4542/4696 (96.7%). Still open on #1936:
  the reZ char-reference shapes and the stG/stH list-union member
  lexicals; plus the moxml#510 addB116 straggler.
- STGH REFRESH ROUND (2026-11-02): lockfile leptris 1.9.399.0 →
  1.9.401.0 (1.9.400 landed late on rubygems; 1.9.401 adds list
  value-space whitespace collapse before facets) — the train
  carried the stG/stH legs of OUR leptris#1936: inline anonymous
  restriction bases drive list-item length and list lexicals are
  collapsed before pattern/enumeration. All four cases flip
  (stG010/012, stH005/007); SimpleType 10→6; suite 4546/4696
  (96.8%), zero regressions. #1936 remainder: reZ char-reference
  shapes, reT51 \D vintage; plus moxml#510 addB116 straggler.
- GROUP-REF ROUND (2026-11-02, PR #217): +11 Group cases (19→8,
  suite 4557/4696 = 97.0%). TWO Ruby defects: (a) `particle_for_type`
  read sequence/choice/all from extension and restriction bodies but
  NOT `group` — a derivation body that is a bare group reference
  compiled to NO content model and the walk enforced nothing
  (groupG/groupH class); (b) `composite_capacity` decided sum-vs-max
  from the PARTICLE's class — for a Group ref it always took the max
  branch even when the group's declaration is a SEQUENCE whose
  members' capacities must ADD (groupH002: one branch of x1+x2 was
  counted as two choice occurrences). Neighbors verified identical;
  zero regressions. Group remainder: groupB009/010 + groupO004
  (false-reject class), groupH008/J003/006/008/L008 under-detections
  (choice-of-group capacity depth).
- ATTRIBUTE-GROUP-REDEFINE ROUND (2026-11-02, PR #218): +8 net
  (AttributeGroup 17→11, Schema 14→12, Attribute 10→9; suite
  4557→4565 = 97.2%). lutaml-model does NOT chase xs:redefine
  targets — the original document was never parsed, so the
  redefined group's self-ref hook had nothing to hook to and
  expansions truncated at the cycle guard. The resolver now chases
  the redefine target itself (relative to the defining file, via
  the repository's source path), indexes it, keeps the ORIGINAL
  declaration as the hook target, and expands the redefining body
  with the self-ref resolved to that original (attgC007/attgD036).
  Wildcards nested in attributeGroup DECLARATIONS reach types
  through the group's resolution (attgD019). All remaining
  AttributeGroup failures are ENGINE-only strict re-checks on
  composed shapes (the moxml#510 thread).
- NOTATION-LENGTH ROUND (2026-11-02): +4 DataTypes cases (16→12,
  suite 4565→4569 = 97.3%). length/minLength/maxLength are
  FORBIDDEN on QName and NOTATION and every type derived from them
  (XSD 1.0 §4.3.1.2) — a restriction carrying them is IGNORED there,
  and the suite expects the instance to validate. The attribute side
  had no such exemption (the element side already did): the rule now
  walks the restriction's base chain — through NAMED simpleTypes,
  depth-guarded — and skips the length-family check when it reaches
  QName or NOTATION (NOTATION_length001/003, NOTATION_minLength003,
  NOTATION_maxLength001; the direct base is a named type one hop
  above NOTATION, so a direct-base check alone would miss them).
  Zero regressions. DataTypes remainder: anyURI shapes (we-accept),
  duration/dateTime/gMonthDay/gYear corners (engine-bound and
  contested-highlight), gMonth_pattern001 (bugzilla 6901 — do not
  chase), double018 (disputed reading).
- REF-NAMESPACE ROUND (2026-11-02): +2 Particles (13→11, particlesDb001/
  Db006). A ref particle names a declaration in ONE namespace, but the
  match path resolved it against the CHILD's namespace first — a global
  declaration duplicated across an imported namespace satisfied the ref
  and foreign substitutes were accepted. The ref branch now prefers the
  declaration in the content-model OWNER schema's target namespace
  (threaded through the match chain), then the child's, then the
  unique-name fallback; parsed particles carry no prefix map
  (lutaml-model discards xmlns), so the owner namespace is the
  strongest signal available. The engine — fed documents one at a
  time — admits the substitute, so a targeted scan on the engine-accept
  path reports the foreign child (scan_cross_namespace_refs). NIL
  owner namespace means UNKNOWN, not "no namespace": resolve(local,
  nil) only matches no-namespace declarations and a hint-loaded
  document can supply a foreign namesake (idH021 regression caught
  and fixed in-round). Zero regressions on the drifted stack.
- STACK DRIFT (2026-11-02, same day): the lockfile is no longer
  committed (owner chore) — measurements resolve fresh and rode
  moxml 0.6.1→0.6.2, leptris 1.9.401.0→1.9.402.0, lutaml-model
  0.8.155→0.8.157 at once. TWO fixes rode in (RegexTest_234,
  stE063); the fixed+EMPTY engine regression cost 9 (leptris-rs#25)
  and reU6 flipped to we-accept (regex class, untriaged). Suite
  4569→4562 raw; 4563 with this round. NET -6 documented, not
  chased — the fixed-empty leg reverses the moment leptris-rs#25
  lands.
- GROUP-CONTENT ROUND (2026-11-02): +13 (Group 8→0 — the family is
  CLEAN at 126/126; Particles Db001/Db006 +2, Ea004/011/018 +3; suite
  4563→4573 = 97.38% on the drifted stack, rspec green). FOUR Ruby
  defects: (a) resolve_group scanned only top-level schemas — a group
  declared in an IMPORTED document (the extension-body shape)
  resolved to nothing (groupB009/010); nested resolved schemas are
  now searched depth-guarded. (b) The NFA wiring missed the
  lutaml-model container classes: a group whose declaration is xs:all
  compiled ORDERED (groupO004), and with_occurrence gave min=0
  particles one phantom extra copy (min=0/max=1 compiled capacity 2 —
  masked for bare elements by the occurrence rule, visible wherever
  nested group bounds lean on this verdict: groupJ003/J006/J008/L008
  accepted forbidden repeats); a max=0 particle compiles to the empty
  fragment (groupH008). (c) type_particles had no complexContent
  restriction branch — a restriction body compiled EMPTY and children
  passed unchecked (groupH008); a restriction replaces the base
  content model. (d) The ref owner-namespace probe resolved ANY
  declaration — including inline ones — so a qualified local namesake
  hijacked unprefixed refs; the probe is GLOBAL-only (resolve_global),
  the unprefixed ref canonically names a no-namespace declaration,
  several distinct prefixed forms of one local name mean deliberate
  disambiguation (no owner guess), and an unresolvable ref matches by
  local name alone. KNOWN GAP left open: particlesQ032 — a
  no-namespace document imported under an EXPLICIT namespace: its
  globals must adopt the import namespace (MS-lenient chameleon
  import; our index keeps them no-namespace so the four e2 refs
  mis-resolve). Zero regressions; the drift entries above remain
  (fixed-empty 9, reU6).
- ATTRIBUTE-PROHIBITION ROUND (2026-11-03): +5 Attribute (9→4,
  attF001/J002/J003/Z007i under-detections + attLa005 fixed-facet;
  suite 4573→4578 = 97.49%, ZERO regressions, rspec green).
  use=prohibited was never enforced — instances could carry a
  prohibited attribute unchecked. The declaration binds now, with
  THREE suite-arbitrated exemptions for incoherent shapes: a
  wildcard admitting the attribute shadows it (attZ002); fixed +
  prohibited is an illegal combo treated as inert (attP031); a
  prohibited member inside an attributeGroup DEFINITION is illegal
  placement the suite ignores (attZ015). A derived type's OWN
  declaration overrides the base chain's prohibited (attZ007v) while
  a restriction body's own prohibited stands (attZ007i). A ref's
  use-site fixed overlays the global declaration in the value check
  (attLa005). Attribute remainder (4): attJ018 + attO009/011
  (engine-silent — queue), attO006 (leptris-rs#25 attribute leg).
- MULTI-DOCUMENT ROUND (2026-11-03): +7 (Schema 12→9 — the schT3/T9/
  T10 redefine trio; ComplexType 4→1, Particles 12→10, Additional
  10→9, IC 7→6 — same-namespace collision pairs; suite 4578→4585 =
  97.64%, zero regressions, rspec green). TWO defects: (a) the
  conformance repository keyed documents by TARGET NAMESPACE, so two
  schemaDocuments sharing a namespace silently overwrote each other
  and only one survived (schT3's redefine pair, both ns-a); a
  same-namespace collision now suffixes the key instead of dropping
  the document — every other case keeps the production one-doc-per-
  namespace semantics (a naive path-key for everything cost 25
  regressions via the unique-name fallback and first-match type
  lookup, caught and reverted in-round). (b) resolve_named_type now
  falls back to the parsed xs:redefine target documents: types living
  only in the target (schT3 b-ct/b-st) resolve for plain references;
  names a redefine BODY redefines stay OFF that path (the body is the
  effective type and is not resolvable here — idF/idG/idH keep the
  lenient path). KNOWN GAPS left open: schA1/schQ1/schD10/schF2
  (hint-composition with same-local-name ct-A across namespaces —
  per-namespace type binding), full type-redefine body semantics
  (the body as effective type with the self-base hook — a
  lutaml-model Redefine model shape study). Remaining Schema 9:
  schA1/Q1/D10/F2 (ours), schD7/G8 (lutaml-model#1087),
  schF1/G2/G7/P2 (moxml#510 composed bindings).
- TYPE-BINDING ROUND (2026-11-03): +3 (Schema 9→8 — schQ1/schF2
  flip; Particles 12→8 cumulatively with the collision round; suite
  4585→4588 = 97.7%, zero regressions, rspec green). Same-local-name
  types across a composition (three documents each declaring ct-A in
  ns-a/ns-b/no-namespace) resolved to the FIRST candidate; the
  resolver now keeps every candidate in document order and prefers
  the one declared in the OWNING declaration's namespace (type
  namespaces indexed at index time), with the no-namespace owner
  preferring the no-namespace candidate; xsi:type overrides and
  extension-base walks thread the deriving type namespace through.
  STILL OPEN: schA1/schD10 (the hinted composition's CHILD value
  checks bind the no-ns int ct-A to the ns-b boolean children —
- CHAMELEON FORM-DEFAULT ROUND (2026-11-11): +1 Schema (schD10;
  suite 4641-effective of 4696 with 5 measurement-budget exclusions,
  zero regressions from this round; rspec 1662 green; rubocop clean).
  RESOLVED BY THE SPEC, not by owner coin-flip: XSD 1.0 §4.2.1
  clause 3.2 converts ONLY the absent target namespace on a
  chameleon include (an exhaustive enumeration: named components'
  {target namespace} + wildcard {namespace constraint}); §3.2.2 and
  §3.3.2 read elementFormDefault/attributeFormDefault from each
  declaration's OWN <schema> ancestor — the chameleon document — so
  the includer's form defaults NEVER apply (schD10: the
  defaults-absent chameleon's group members stay unqualified beside
  a qualified includer). index_schema threads the adopted namespace
  down includes unchanged and every declaration now reads its own
  document's defaults; the includer-defaults threading is removed.
  ctE018 unaffected (its documents share identical defaults — only
  the namespace adoption ever mattered). New resolver specs pin both
  properties (namespace adoption + own-document defaults).
  MEASUREMENT PROVENANCE for this round's ledger: batch 4400 was
  assembled from a per-case subprocess sweep with a 90s watchdog —
  45/45 measured pass, 5 excluded on budget
  (Regex_w3c/reZ003v/005v/005i/006v/006i — the nested-repeat
  instances drive our per-element walk into minutes-long quadratic
  cost; reZ003v's verdict is probe-established true at 125s warm/
  410s cold; the others unestablished). Batches 200 and 300 needed
  re-runs: the morning worker's attO009/011 + attZ014a/b failures
  were TRANSIENTS (fresh re-runs 50/50; isolated probes pass with
  this round's tree) — most plausibly poisoned by the mid-run
  lockfile churn. NON-ROUND FINDINGS registered below: the moxml
  0.6.4 character-reference regression (train pinned back), the
  schR2 stack overflow (masked by its expected-invalid expectation),
  and the schG1/G4/G7 drift (fail in fresh isolation on origin/main
  stash-verified — inputs/gems/ruby verified identical to the 4641
  era; mechanism not isolated in-round; owner follow-up).
- NESTED-TYPE-CANDIDATES ROUND (2026-11-11): +2 (schG2 — a baseline
  parked failure — and the schG1/G4/G7 "drift" trio resolved as REAL
  DEFECTS, not environment: named_type_candidates appended only ONE
  nested candidate per root schema — find_nested_named_type returned
  the first depth-first match and stopped, so a composition importing
  same-named types two levels deep (schG1: a→b→c) NEVER listed the
  deepest candidate; the owner-ns preference missed and list.first
  (ns-a's ct-A) typed the ns-c element — the '123'-is-not-boolean
  swap. find_nested_named_types now collects EVERY match across the
  whole nested tree in document order). SUITE 4637/4696 measured +
  5 budget exclusions (reZ nested-repeat, unchanged), ZERO
  regressions (stash-attributed per row), rspec 1663 green,
  rubocop clean. schR2 stack-overflow note unchanged (crash masked
  by expected-invalid, counted per convention).
- SCH R2 STACK OVERFLOW FIXED (2026-11-12, round shipped): the
  SystemStackError on Schema_w3c/schR2/schR2.i (expected invalid;
  masked as pass by the crash-as-invalid convention) is OURS, not
  lutaml-model's — the infinite recursion cycles between the
  §4.2.2 redefined group body and the redefine TARGET (two DISTINCT
  objects reachable by the same group name b-g2), so an OBJECT-keyed
  guard misses it; the cut is NAME-keyed and PATH-scoped in both
  walkers: leaf_particles marks the group name on its ancestry
  (same name cannot expand within its own ancestry; sibling reuse
  still expands fresh) and ContentModelMatcher#compile_group keeps
  the same path discipline over resolved containers. LEDGER vs the
  1.2.110 baseline: 4637/4696 measured + the same 5 reZ budget
  exclusions, ZERO regressions, and batch 4450's crash list is
  EMPTY (schR2.i now assesses honestly to invalid instead of
  overflowing). PROVENANCE: batch 03000 was carried over from the
  1.2.110 ledger — regex-pattern-only cases whose walk never
  touches the guards (the batch's reI003 quadratic tax made a
  re-run cost-prohibitive on the contended machine). Also filed
  lutaml/moxml#540 this round (the 0.6.4 attribute char-ref
  regression below; repro included).
- TRAIN ADOPTION COMPLETE (2026-11-12, release pending): the
  measurement train moves to moxml 0.6.2→0.6.6 + leptris
  1.9.406.0→1.9.418.0 (moxml#540 CLOSED — the attribute
  character-reference decode is verified restored: attr
  `&#x2190;` decodes to "←" on 0.6.6). SUITE 4644/4691 measured
  (98.96% of measured) + the same 5 reZ budget exclusions (the
  nested-repeat walks still exceed the 90s per-case watchdog on
  418 — a mid-bisect "faster reZ" reading was sweep-churn noise).
  WINS +11: attgD019/020/021/022/025/027/029/031/033/034 (the
  strict-attribute class through chameleon/imported attributeGroup
  refs — the moxml#522 thread, FIXED at last) and elemZ020
  (leptris-rs#46, the substitution binding). REGRESSIONS −4:
  wildZ013b/c (FILED leptris-rs#72 — strict anyAttribute admission
  through namespace-less-import wildcards now reports "not
  declared (strict)"; the flip is between 1.9.409.0 and 1.9.410.0,
  bisected) and attZ014a/b (FILED leptris-rs#73 — the
  multiple-xs:ID-per-element pair drifted to the XSD 1.1 reading;
  suite-contested 1.0-invalid/1.1-valid, harness takes the 1.0
  expectation). NOT carried by this train: the leptris-rs#45
  stE050/055/065/066 legs and attgC035-038 (still failing on 418 —
  the 407-era wins were lost somewhere in 408-418 and have not
  returned). TOOLING LESSONS, both the hard way: (a) moxml 0.6.6
  CANNOT drive leptris ≤ 1.9.409.0 — the adapter reports unusable
  and silently falls back to nokogiri, so probes answer without an
  engine; check for the fallback warning before trusting any
  probe; (b) `bundle lock --update` RE-RESOLVES to latest and
  silently undoes pin edits — pins go lockfile-version-edit +
  `bundle install` + an installed-version verify, never
  `bundle lock`; (c) the per-case sweep's verdict column stores
  the RAW validity boolean — expected-INVALID rows reading false
  are PASSES; the first assembly inverted them and manufactured 9
  phantom reZ regressions before the correction.
- QUADRATIC-DISPATCH ROUND (2026-11-12, release pending): the
  per-rule profile on reZ003v (a trivial `[\w]` pattern over a
  232KB instance of ~65k `<value>` siblings) showed the RULES at
  ~3.3s and the DISPATCH at ~100-370s — `same_name_sibling_index`
  scanned the parent's raw children per element (O(N) per child,
  O(N²) per parent) TIMES five category walks, and
  `positional_children` re-walked the parent's particle tree per
  element. THREE cuts, all semantics-preserving: (a) the sibling
  ordinal is now a per-parent identity-keyed map built in ONE
  O(N) pass (running same-name count — identical to the old
  take(position).count reading); (b) the dispatch skips the scan
  when the content model holds at most ONE same-named candidate
  (positional binding only matters for DUPLICATE declarations,
  isDefault079); (c) positional_children memoizes per
  (declaration, name) on the resolver (schema immutable once
  indexed). reZ003v validate 373.6s → 2.94s (127×); rspec 1663
  green and 40s faster; rubocop clean. LEDGER: 4649/4696
  (98.91%) — the FIRST FULL-DENOMINATOR MEASURE of the campaign:
  ALL 94 batches completed in one rake run, the 5 reZ budget
  exclusions RETIRED (reZ003v/005v/005i/006v/006i measured and
  PASSING in-run), and the batch-03000 carry-over convention
  RETIRED (reI003's tax was the same dispatch overhead, not regex
  backtracking — 50/50 fresh). ZERO regressions vs the 1.2.112
  ledger (47 still-failing in both — the standing remainder:
  contested 24, the upstream filings' legs, the parked redesign
  tails).
- REMAINDER-CLASSIFICATION ROUND (2026-11-12, release pending):
  the live ledger re-derived the queue (the memory's schA1/D10
  gaps were STALE — all three pass since the chameleon/type-
  binding rounds); the 47-case remainder splits into 13
  filed-upstream, ~25 contested/disputed, and NINE ours. ALL
  NINE FIXED, zero regressions — four mechanism families:
  (a) DERIVATION COMPLETENESS (stZ054/055/056/073b/ba): §4.1.2
  anySimpleType is the ur-simple root — EVERY simple type derives
  from it, restriction-of-builtin chains and pure lists/unions
  alike, and a simpleContent derivation over a builtin reaches it
  transitively; a BUILTIN override owes the §3.3.4 check against
  NAMED declared types via the BUILTIN_ANCESTORS table
  (ValueSpace) — identity or declared-in-ancestry, xs:anyType
  derives from nothing but itself (stZ056), restriction-of-union
  does NOT admit members (stZ073b), direct unions do (the
  elemT071 rule, builtin members included). (b) NFA LOOP-BRANCH
  BYPASS (particlesA013 + the matcher probe): with_occurrence's
  unbounded branch wired ε-edges from the FIRST body copy's exit
  to final — with min ≥ 2 those bypass the mandatory unrolled
  copies and accept after one consumption; the edges are
  redundant at min ≤ 1 (cursor == exit_state) and removed.
  (c) CHOICE-MIN EMPTY BRANCH (particlesIe004): a branch whose
  minimum is zero satisfies the choice with the EMPTY sequence —
  the choice's own minimum cannot fail on a zero count.
  (d) BLOCK IN WHOLE OR IN PART + EXTENSION TEXT (particlesIg003,
  addB114): §3.3.4 blocks the derivation CHAIN — any_type_chain_
  kinds walks every hop to the ur-type (a bare complexType
  restricts anyType per §3.4.3, so ext→base→anyType carries a
  restriction hop that block="restriction" catches), and a
  simpleContent EXTENSION's text validates against the
  extension's base type (addB114: '62' violates base A's facets
  through E-A; the branch previously had only a comment).
  Also routed products AT the OccurrenceProductGuard cap to the
  Ruby NFA (`< CAP` — the engine answers lax on wildcard
  minimums there) and admitted the parsed Xml::Schema::Xsd::Any
  class to PARTICLE_TYPES + the matcher wildcard dispatch.
  SUITE 4658/4696 (99.19%) — first measure above 99; rspec 1663
  green; rubocop clean. REMAINDER 38: 13 filed-upstream
  (leptris-rs#72/#73, #45 legs, attgC035-038), ~25
  contested/disputed (reJ 14, reS/reT/reU/reDH vintages,
  attZ014a/b 1.1 drift, gMonth_pattern/double018, particlesZ001).
  TOOLING NOTE: rubocop -A broke the tri-state
  builtin_derivation_cover — the nil ("not a builtin") became
  false, which would have flagged every schema-type override
  undervalued; caught by re-reading the -A diff (the standing
  predicate-nil lesson, now with the rename fix applied).
- RIDE-419 ROUND (2026-11-13, release pending): leptris
  1.9.419.0 closed BOTH overnight filings — leptris-rs#72
  (wildZ013b/c: the namespace-less-import wildcard admission
  restored) and #73 (attZ014a/b: the multi-xs:ID 1.0 reading
  restored). The ride also surfaced that OUR fixed-value check
  was lexical-only where the suite demands VALUE-space equality
  through a union's first-accepting member (§4.1.7): stE050
  ('true' == fixed '1' as boolean-true) and stE055 (float forms)
  now pass via ValueSpace.union_member_value_key + the
  fixed_value_space_equal? comparison in TypeValidationRule
  (union members split per the established member_types.to_s.
  split pattern — Array() on the attribute yields ONE
  space-separated string, which silently never matches; three
  call sites corrected, including a latent one from the previous
  round). stE065/066/096 remain ENGINE-bound — filed
  leptris-rs#74 (the engine's own fixed-value comparison is
  lexical-only for unions); attgC035-038 remain FACADE-bound —
  filed moxml#545 (the closed-#522 thread's uncovered legs: the
  strict re-check false-reports attributeGroup-redefine §4.2.2
  hook members). SUITE 4664/4696 (99.32%), zero regressions;
  rspec 1663 green; rubocop clean. INCIDENT (recovered
  in-round): threading repository: into validate_fixed_content
  via a bulk gsub landed a call inside validate_builtin_type,
  whose scope has no repository local — NameError on every
  builtin-typed element, a 686-case regression wave that
  briefly looked like a leptris-419 breakage; the pin-back
  battery exonerated the train (the wave reproduced on 418)
  and the signature fix recovered the battery. LESSON: when
  threading a parameter through call sites, verify the RECEIVER
  method's signature carries it — a mechanical gsub crosses
  scope boundaries silently, and the crash-as-invalid
  convention turns the NameError into wholesale false verdicts.
- MODEL-175 RIDE (2026-11-13): lutaml-model 0.8.167→0.8.175
  (eight upstream releases; the gemspec floor already admits
  them) — CONFORMANCE-NEUTRAL, verified by a full 94-batch
  re-measure: 4664/4696 identical per-set to the 1.2.115
  ledger, zero regressions. rspec 1663 green. The lockfile is
  an untracked local pin (the standing policy); no release
  dispatched for this docs-only round.
- RIDE-420 ROUND (2026-11-13, release pending): leptris
  1.9.420.0 + moxml 0.6.9 close BOTH filings — leptris-rs#74
  (the engine's union fixed-value comparison now value-space)
  and moxml#545 (the facade strict re-check admits the
  attributeGroup-redefine §4.2.2 hook members). SUITE
  4671/4696 = 99.47% — the ENTIRE non-contested set is GREEN:
  every remaining measured failure (25) is in the contested/
  disputed family above. The ride also completed OUR fixed-value
  machinery to full family coverage: the union/list branch skips
  the whole-lexical canonical collapse (a union's whitespace
  semantics live on its members — stE063: fixed 'abcd edfgh\n'
  is not 'abcd edfgh' under normalizedString), and
  union_member_value_key grew the missing branches the family
  exposed one case at a time (QName/NOTATION keyed by the
  prefix:local form — binding equivalence highlighted; NMTOKENS/
  IDREFS/ENTITIES as ordered item sequences; named list members
  keyed item-wise through the item type, named unions nested).
  Batch crosstalk note: the stE fixed family flaked one case at
  a time across 4450/4500 reruns (stE065/066 → stE069 → settled
  50/50 both) — isolation probes are the honest verdict, and
  every family member passes in isolation. rspec 1663 green;
  rubocop clean.
- XSD-1.1-HARNESS ROUND (2026-11-14, #269 phase 1, release
  pending): the suite harness is VERSION-CONDITIONAL — the Case
  model parses every `<expected>` entry into a per-version map
  (unversioned entries apply to the suite default 1.0) and
  `expected_for(version)` selects it; `measure` takes a version
  (DEFAULT_VERSION = "1.0", byte-equivalent to the old
  first-expected EXCEPT for two order bugs the lookup fixed:
  float018_1917 and dateTime011_2008 list their 1.1 expectation
  FIRST, so the first-expected convention measured them against
  the 1.1 reading — both were FALSE PASSES on a technicality).
  1.0 LEDGER 4671 → 4669: the two corrected cases now fail
  honestly (verdict valid, 1.0 expectation invalid — the 1.1-only
  relaxations our 1.0 implementation does not implement), joining
  the version-split bucket. The rake task accepts
  W3C_SCHEMA_VERSION=1.1 (batch files land in tmp/w3c_batch_11/).
  THE SPLIT SURFACE (16 cases): 10 schema-version splits (the 1.0
  reading stays authoritative per the contested policy — our
  implementation satisfies 1.0 on 6, fails honestly on 4) + 6
  Unicode-vintage splits (reS/reT/reU, unaffected — the version
  selector does not apply and they fall back to first-expected).
  1.1-reading satisfaction: 4/16.
- XSD-1.1-PHASE-2 ROUND (2026-11-14, release pending): the 1.1
  relaxations land behind explicit configuration —
  ValidationConfiguration.schema_version ("1.0" default) + the
  version arbitration in ValidationJob: under a non-1.0 dialect the
  engine's 1.0-only strictness findings (the one-ID-per-element
  marker, parseable since leptris-rs#73's restoration) arbitrate
  out; the rule engine's own 1.0-shaped checks stay. The harness
  threads the version into the config, so
  `W3C_SCHEMA_VERSION=1.1 rake conformance:w3c:run` now measures
  the 1.1 reading with the arbitration engaged. VERIFIED: attZ014a/b
  read invalid under 1.0 and VALID under 1.1 (the multi-ID case
  satisfies BOTH readings per version — no more contested-adjacent
  loss); float018/double018/dateTime011/particlesZ001 keep their
  engine-accepting verdicts (already the 1.1 reading). Phase 3
  (assertions/CTA/openContent/override, moxml#460-dependent)
  remains designed, not built.
- JSON-SCHEMA-EXPORT ROUND (2026-11-14, #133, release pending):
  the interop item's three parts land — (1) the SPA export action:
  GET /api/json-schema in ServeCommand (every package schema as its
  draft-2020-12 document via JsonSchemaExporter) and the
  "Export JSON Schema" button in the playground toolbar
  (downloads the bundle); (2) OUR half of the cross-repo golden
  spec: spec/fixtures/json_schema_golden/t_person.json pins the
  exporter's output byte-for-byte (a diff is a contract break —
  lutaml-jsonschema consumes this shape); (3) the docs cross-link
  (docs/JSON_SCHEMA.adoc "Consumers" + "Serving"). Endpoint
  verified live (200, draft-2020-12). lutaml-jsonschema's
  mirror-image spec stays their side (the issue's "say the word"
  is the owner's call).
- RIDE-0610 NOTE (2026-11-14): moxml 0.6.10 + leptris 1.9.420.2
  (the perf-bound release) probed green on the battery and the
  FULL measure is CONFORMANCE-NEUTRAL: 4669/4696 identical to the
  1.2.119 ledger (the diff's two "regressions" vs the older
  comparator are the registered harness-order corrections, not
  train movement). ADOPTED. moxml#460 is CLOSED but
  the engine's assertion EVALUATION is not shipped: the facade
  compiles 1.1 syntax (vc:minVersion + xs:assert) yet accepts
  assertion-violating instances silently (probe: sum(a) > 0 with
  a=-5 → no findings); the finding is posted on #460 with the
  repro — phase 3 stays engine-gated until evaluation lands.
- XSD-1.1 MEASURE (2026-11-14): the FIRST 1.1-reading measure —
  `W3C_SCHEMA_VERSION=1.1 rake conformance:w3c:run` over all 94
  batches: 4672/4696 (24 failures). The 1.1 reading satisfies six
  of the ten schema-version splits (float018/double018/
  dateTime011/particlesZ001 pass; attZ014a/b pass via the
  one-ID arbitration; net −3 vs the 1.0 ledger's 27, the fourth a
  batch-crosstalk ±1). THE SCOREBOARD FINDING: the pinned suite
  (7bc3365) contains NO enumerable 1.1-feature testGroups — the
  assertion/CTA/override/notQName schema files exist in vendor
  (saxonData/Override, wgData/sg, saxonData/VC) but their
  testGroups are absent from the measured set (unresolvable or
  unenumerated schemaTests), so moxml#460's per-category
  acceptance scoreboard cannot be produced from this suite
  version; producing it needs a newer xsdtests snapshot — an
  owner decision (the pinned SHA moves, the 1.0 ledger
  re-baselines).
- RIDE-BLOCK 420.3 (2026-11-15): leptris 1.9.420.3 ("the
  consumer-contract attribute carries the namespace URI") is
  UNRIDEABLE — it pairs with an UNRELEASED moxml: 0.6.10's
  LaneAttribute takes 2..3 args and the 420.3 native factory now
  passes 4 (the ns_uri face), so EVERY attribute access detonates
  (ArgumentError from adapter/leptris.rb:118; the suite
  enumeration collapses to zero cases). The fix exists on moxml
  main (c1838b9, LaneAttribute + ns_uri) but 0.6.10 shipped
  before it. PINNED BACK to 1.9.420.2 (the last working released
  pair: 0.6.10 + 420.2, battery green). FILED moxml#551 (the
  pairing report + the release-priority note: 0.6.11+ carrying
  c1838b9 — and ideally a MINIMUM_BINDING_VERSION floor at
  420.3 — unlocks the ride; the adapter's floor gate is the
  mechanism). LESSON: the ride loop's probe caught the break
  BEFORE any measure ran — the adapter-floor check belongs in
  the battery.
- RIDE-421 ROUND (2026-11-15): the block clears — moxml 0.6.11
  RELEASED (c1838b9's LaneAttribute ns_uri face) and leptris
  1.9.421.0 (the perf/CI round) shipped the same day; the stack
  rides BOTH (the fresh resolve also flushed the torn
  lockfile-git-section state from the blocked attempt — lockfile
  regenerated from scratch). Battery 8/8 green, full measure
  CONFORMANCE-NEUTRAL: 4669/4696 identical to the 1.2.120
  ledger (the diff's two rows vs the older comparator are the
  registered harness-order corrections). ADOPTED; rspec 1668
  green. moxml#551 resolved-and-confirmed (0.6.11 + 1.9.421.0 =
  the first working released pairing). Docs-only round, no
  release (the gemspec floors already admit moxml 0.6.11).
- RIDE-0612 ROUND (2026-11-15): moxml 0.6.12 (the same-day
  revert of the consumer-contract binding on the facade classes —
  a measured regression) rides CONFORMANCE-NEUTRAL: 4669/4696
  identical to 1.2.120, battery 8/8, rspec 1668 green. The
  pairing with leptris 1.9.421.0 HOLDS (the revert removes the
  measured regression without losing the ns_uri face — the
  attribute access that broke on 0.6.10 + 420.3 stays working).
  #556 (the assertion evaluation) remains open and unshipped.
  Docs-only round, no release.
- RIDE-1616 ROUND — THE ASSERTION WAVE (2026-11-25): moxml
  0.6.14→0.6.16 + leptris 1.9.422→1.9.442 (the nine-train wave)
  ship the #556 acceptance: xs:assert now EVALUATES (probe: the
  `sum(a) > 0` violation produces the assertion finding; the
  valid instance passes clean — the same probe that documented
  the acceptance gap twice). The stack rides moxml 0.6.16 +
  leptris 1.9.442.0 + lutaml-model 0.8.178. LEDGER: 1.0 = 4669/
  4696 identical to 1.2.120 (zero regressions); 1.1 = 4672/4696
  with ALL 24 failures in the contested set (reJ/reS/reT/reU
  vintages, gMonth_pattern, elemZ016, reDH7a — no
  assertion-category failures). #556 closed-as-completed is now
  TRUE on the released pair. #269 phase 3 (the 1.1 SOM
  constructs + rule wiring) UNBLOCKS. Hygiene rides along: the
  interop/som boards updated (the export action done; the
  model-export/Metanorma/Schematron items carry their filed
  issues #290-#292), the DIM exporter documented in the README.
  Docs-only round, no release (the floors admit the stack).
- RIDE-0618 ROUND + HIERARCHY SLICE (2026-11-25): moxml
  0.6.17→0.6.18 + leptris 1.9.443 ride CONFORMANCE-NEUTRAL —
  1.0 = 4669/4696 identical to 1.2.120 (zero regressions),
  1.1 = 4672/4696 stable (24 contested). #289's hierarchy
  DATA LAYER ships: the serializer derives per-type derivation
  chains from the serialized base links (the analyzer-index
  plumbing drift — find_type + registry unpopulated on the
  loading paths — recorded on the issue), and type cards render
  the chain-to-root. The SPA graph views, search ranking, usage
  matrix, coverage view, and a11y pass remain on #289.
  Docs-only round, no release.
- SERVE-PLAYGROUND ROUND (2026-11-14, release pending): the
  comprehension pillar's killer feature lands — `lutaml-xsd serve
  PACKAGE.lxr` serves the built SPA plus a JSON validation API.
  The seam decision (CLI vs HTTP) resolves to HTTP: ServeCommand
  extracts the package's schemas and parses them with the EXACT
  recipe the W3C suite harness measures with (location-aware,
  collision-suffixing Runner::Repository), then WEBrick serves
  frontend/dist + POST /api/validate through ValidationJob.
  WEBrick loads LAZILY and stays Gemfile-side only — never the
  gemspec (the optional-tooling rule); the serve command tells
  the user to add it. PlaygroundView (Vue) posts pasted/uploaded
  instances and renders findings with code/severity/location/
  message; the beaker icon in the SPA header links to
  #/playground. Verified live: package round-trip valid/invalid
  both directions, 400 + request_error on malformed input,
  static serving 200, frontend build + vitest green.
  TODO.docs-spa.md's playground checkbox is DONE; click-through
  and the instance tree remain deferred.
- TRAIN ADOPTION REGRESSION — CHARACTER REFERENCES (2026-11-11):
  the 2026-11-10 adoption verdict ("conformance-IDENTICAL") was
  WRONG for one class: moxml 0.6.4 stopped decoding numeric
  character references in attribute values. Minimal repro:
  `Moxml::Context.new.parse('<x a="&#x2190;"/>').root.attributes.
  first.value` → "←" on moxml 0.6.2, literal "&#x2190;" on 0.6.4.
  FILED lutaml/moxml#540 (2026-11-12; repro: attribute values keep
  the reference literal while element text decodes on 0.6.4).
  Downstream this breaks the whole UNICODE-BLOCK pattern-facet
  class — Regex_w3c Arrows/MathematicalOperators/
  ArabicPresentationForms-A/CJKCompatibilityForms/
  HalfwidthandFullwidthForms/Specials etc. validate on
  moxml 0.6.2 + leptris 1.9.406.0 and fail on 0.6.4/1.9.415.0
  (attribute_pattern_violation on character-reference values,
  e.g. Regex_w3c/Arrows/Arrows.v). The adoption's 94-batch diff
  compared TOTALS against the old-train baseline; the per-batch
  regression class slipped through (baseline_4641's batch_04400
  was 50/50 old-train). The pattern facet path itself is our Ruby
  XsdRegex — the drift sits in the ENGINE's attribute-value
  parsing. VERDICT: the measurement train is PINNED BACK to
  moxml 0.6.2 + leptris 1.9.406.0 (the baseline's train; untracked
  Gemfile.lock) until moxml restores character-reference decoding;
  the finding goes to our moxml/leptris repos with the minimal
  repro for the owner to act on. The 2026-11-10 adoption entry
  above is superseded by this one.
- TRAIN ADOPTION (2026-11-10): the measurement train moves to
  moxml 0.6.4 + leptris 1.9.415.0 (from the pin-back's 0.6.2 +
  1.9.406.0; local Gemfile.lock only — untracked, and the gemspec
  floors already admit both). VERDICT: conformance-IDENTICAL —
  4640/4696 = 98.81%, zero regressions and zero fixes against the
  verified 4640 baseline across all 94 batches. The moxml team's
  wave report (#529 5 cases + #522 attgD 16/16 "fixed") does NOT
  translate through our pipeline — the attgD/attgC survivors remain
  failing identically on the new train; their facade verdicts and
  our pipeline reading still disagree (registered, not chased).
  A first adoption attempt measured on a STALE branch (pre-rounds
  A-G) produced 198 phantom regressions — the tree, not the train;
  discarded with the branch. The remaining register is unchanged:
  schD10 (owner decision), the disputed/contested set, the
  moxml-rs engine arcs.

  'true' vs xsd:int — the per-child type plumbing under hint
- PARENT-CONTEXT ROUND G (2026-11-09): +1 Additional (addB188;
  suite 4639->4640 = 98.81%, pending measure confirm). AN UNDECLARED
  element anchored by a RESOLVABLE xsi:type assesses against that
  named type (XSD assessment semantics; addB188: the root's
  attributes check against t — xml:blah2 is undeclared and rejects,
  while addB187's DECLARED xml:blah passes). The capability audit
  the first dispatch attempt needed: resolver content_model_for +
  attribute/structure/type rules tolerate ComplexType schema
  arguments (the occurrence rule's schema_argument →
  content_model_for was the crasher); the structure rule anchors the
  instance's OWN name for assessed types; xml:-prefixed attribute
  refs resolve through the imported xml-namespace schema (whose
  documents carry NO target namespace — the declaration lives under
  no namespace, so the exact-ns match admits it only for
  xml-qualified instance attributes). PARKED: schD10 (chameleon
  form-default owner decision).

  layering), full type-redefine body semantics.
- PARENT-CONTEXT ROUND F (2026-11-09): +1 Element (QFE1700c1;
  suite 4638->4639 = 98.79%, pending measure confirm). THE
  SKIP-SUPPRESSION FOLLOWS THE MATCHER'S DETERMINISTIC ASSIGNMENT:
  the NFA records the leftmost assignment (earliest compiled
  accepting transition per child, occurrence bounds included — the
  graph structure encodes them, so a 1..1 skip stops claiming after
  its single consumption and a later element particle claims the
  next match). The content rule publishes the claims through the
  shared collector (both the native-handled and the matcher paths),
  keyed by the child's STABLE NATIVE node (moxml wrappers are not
  identity-stable — and the claims walk itself must run on the SAME
  wrapper objects the match memo keyed); the suppression consult
  assesses claimed-by-declaration children. QFE1700c1: the ref
  claims the second e2, whose nilled-with-content violation fires.
  Debug trail (for the record): three identity mismatches stacked —
  wrapper-vs-raw keys at publication, wrapper-vs-native at consult,
  and the greedy walk receiving raw nodes while the memo keyed
  wrappers. PARKED: addB188 (ComplexType-capability audit),
  schD10 (chameleon form-default owner decision).
  CORRECTION (2026-11-10): the claims mechanism below was LOST —
  a concurrent reset --hard wiped the code commit before its push,
  and only this registration rode out with PR #252. QFE1700c1 is
  NOT fixed: the 1.2.107-era "pass" was a crash-as-invalid artifact
  (the orphaned consult crashed skip-wildcard cases into
  unassessable verdicts). The mechanism is RE-LANDED (round H,
  2026-11-10: the NFA records the leftmost assignment and the
  suppression consults it — a correctness property; the 4640 score
  was already delivered by the round G tree, QFE1700c1 included).

- RIDE-407 PIN-BACK (2026-11-05): the leptris 1.9.407.0 + moxml
- PARENT-CONTEXT ROUND E (2026-11-09): +2 (Schema schA1,
  Particles particlesA002; suite 4636->4638 = 98.76%, zero
  regressions across all 94 batches, rspec green, the four-family
  starvation sweep showing only the 8 known parked/contested). THE
  CHILD→PARTICLE BINDING IS FULLY GENERAL: positional_children
  dropped the duplicate gate — EVERY named child binds through its
  parent's content model (schA1's same-local-name a1/a2 across three
  namespaces resolve through the OWNING parent's type, not the
  name+namespace guess that cross-bound an xsd:int namesake), with
  the attempt-3 guards intact: every candidate particle INDEXED
  (form/ns metadata survives) and the binding's expected namespace
  must AGREE with the child's own (particlesQ016). The attempt-3
  wall (277 regressions from raw-particle binding) is broken: the
  wide DataTypes/Element/Particles/IC sweep is clean. PARKED:
  schD10 (the chameleon form-default conflict — the suite wants the
  chameleon doc's OWN unqualified elementFormDefault while ctE018
  needed the includer's attributeFormDefault; owner decision on
  which xmllint behavior is normative), QFE1700c1 (the suppression
  must follow the NFA's child→particle assignment — matcher
  surgery), addB188 (the ComplexType-capability audit).

  0.6.3 + lutaml-model 0.8.166 train carried fixes (the FULL #45
- LAX-OBIGATION ROUND (2026-11-08, parent-context round D): +5
  DataTypes (duration028/029/030, dateTime013, gMonthDay006; suite
  4631->4636 = 98.72%, pending measure confirm). THE LAX WILDCARD
  OBLIGATION (XSD 1.0 §3.10.4) now runs: a wildcard-governed
  attribute whose declaration IS AVAILABLE (resolved in the
  attribute's OWN namespace, checked against the declaration's
  expected namespace — the exact-ns discipline that killed the
  first attempt's name-based mis-typing) is VALIDATED against it.
  duration028: the lax-governed "P" hits the global xs:duration
  declaration and rejects. The unexpected-attribute check splits
  into admission / strict-undeclared reporting / the obligation.
  The prior dead-end's regression shapes (idF/G comps, ctZ011_b,
  elemZ014, schQ1, wildZ004) re-verified clean. PARKED REMAINDER:
  QFE1700c1 (matcher assignment), addB188 (ComplexType-capability
  sweep), schA1/D10 (child-value binding).

  stE legs, the #522 attgC four + attgD mostly + attJ018 +
- PARENT-CONTEXT ROUND C (2026-11-08): +1 Additional (addB065;
  suite 4630->4631 = 98.61%, pending measure confirm). A declaration
  carrying a FIXED value constraint rejects xsi:nil=true outright
  (XSD 1.0 §4.2.3 as the errata reads it; xmllint: "cannot be
  'nilled' because there is a fixed value constraint defined for
  it") — the nil-true branch now reports xsi_nil_with_fixed and
  treats the element as nilled-handled. PARKED same-day: addB188
  (an undeclared root anchored by xsi:type must assess against the
  named type — the override-type dispatch was TRIED and reverted:
  constraint-category rules assume Element schema_defs and crash on
  ComplexType; the fix needs a per-rule ComplexType-capability
  audit, a sibling of the parent-context charter). addB187's valid
  twin re-verified after the revert.

  schF1/P2, stE065/066/096) AND a WHOLESALE 407 regex regression:
- PARENT-CONTEXT ROUND B (2026-11-08): +1 Additional (isDefault079;
  suite 4629->4630 = 98.59%, zero regressions, rspec green).
  POSITIONAL BINDING for duplicate same-named locals: a model with
  two regvalueop locals carrying DIFFERENT fixed values never bound
  the second child to the second particle — the name-only dispatch
  always hit the first. The engine computes each child's same-name
  sibling index (on the RAW moxml nodes — wrapper objects are not
  identity-stable across accessor calls, the IdUniquenessRule
  lesson) and dispatches the positionally-bound declaration when
  (a) the parent's model holds MORE THAN ONE same-named particle,
  (b) every particle is INDEXED (attempt-3's starvation guard: raw
  parent-model particles carry none of the form/ns metadata the
  rules assume — resolver positional_children returns [] otherwise),
  and (c) the candidate's expected namespace AGREES with the child's
  (particlesQ016's global/local namesake guard). The ordered walk
  keeps a PER-CALL visited set — the resolver's
  each_particle_element memoizes on the instance and would poison
  repeats. LESSON: scripted line-surgery on lib files dropped a
  class end and leaked methods to top level (runtime-only
  uninitialized-constant failures, caught by sentinel probes) —
  structural edits go through the Edit tool only. Remaining parked
  (matcher-assignment + root-assessment shapes): QFE1700c1,
  addB065, addB188, schA1/D10 + the lax-wildcard six.

  ~177 cases — the ENTIRE Unicode-block escape family (~80
- PARENT-CONTEXT ROUND A (2026-11-08): +1 Errata10 (errC007; suite
  4628->4629 = 98.57%, zero regressions, rspec green). The
  parent-context redesign opens with an ENGINE-LEVEL win: anyType
  content is LAX — a child validates only against a declaration in
  its OWN namespace, so a strictly-unresolvable child of an anyType
  element (including one the namespace fallback would have served
  from a targeted schema) is lax-undeclared and its subtree escapes
  assessment (the suppression rides the existing skip-wildcard walk,
  hereditary like QFE1700a1). The resolver gains resolve_strict
  (exact-namespace only) and the shared anyType reference check.
  errC007's contract is now enforced WITHOUT the namespace-fallback
  narrowing that regressed five substitution/import shapes — those
  lookups never touch this path. Round B (next): positional binding
  for duplicate same-named particles (isDefault079) — ordered
  per-call walk (the resolver's visited_particle? memoizes on the
  instance and would poison repeats), gated on >1 same-named
  particles AND all indexed (@namespaces.key? — the attempt-3
  starvation guard).

  \p{Is...} per-block tests) plus the reL/reP/reQ/reR/reS/reT
- ANYSIMPLETYPE-WHITESPACE ROUND (2026-11-07): +1 Additional
  (test93160; suite 4627->4628 = 98.55%, pending measure confirm).
  xs:anySimpleType's whiteSpace is PRESERVE — the ur-simple type
  canonicalizes nothing — but the fixed-compare whitespace rule fell
  through to collapse, so whitespace-padded text equaled the fixed
  value. The element- and attribute-side whitespace maps now send
  anySimpleType to preserve; the fixed compare is a RAW-LEXICAL
  compare (xmllint: the padded actual does not match the fixed).
  PARKED same-day classifications (the per-position binding wall —
  the parent-context redesign charter): isDefault079 (two same-named
  locals with DIFFERENT fixed values — the second child binds to the
  second particle; we mis-bind to the first; xmllint validates),
  QFE1700c1 (skip-suppression must follow the matcher's DETERMINISTIC
  assignment — the ref particle takes its e2 and validates its
  content, not the skip-wildcard hereditary escape), addB065
  (xsi:nil=true on non-nillable silent), addB188 (xsi:type-assessed
  undeclared root skips the attribute check). errC007's namespace
  fallback narrowing REVERTED after 5 regressions (addB132/ctZ007/
  elemZ021b/f/elemZ023 lean on the lenient fallback for
  substitution/import shapes) — parked with the same charter.

  series — filed leptris-rs#47; moxml 0.6.3 regressed 5 attribute
- WILDCARD-LAYERING ROUND (2026-11-07): +3 Wildcards (wildZ013b/c
  valid, wildZ013e invalid; suite 4624->4627 = 98.57%, zero
  regressions, rspec green). THREE defects: (1) attributeGroup refs
  nested in content parts never contributed their anyAttribute
  wildcards (wildZ013b — the extension's attG2-51 ref); (2) the
  derivation wildcard list admitted with plain UNION semantics where
  same-type wildcards must INTERSECT (wildZ013e: intersection1's
  ##other + ##local b c give set(b, c) — absent-ns attributes fail
  ##other) — collect_any_attribute now returns one GROUP per
  derivation layer: groups union (the extension union, ctH011
  unchanged), members intersect; (3) the chameleon import's ##other
  evaluated against the INCLUDER's target namespace — the
  per-wildcard owner tns (indexed for attributeGroup declarations
  and redefine bodies now) evaluates a chameleon's ##other against
  its own ABSENT target (wildZ013c's ##local b c + ##other(not-
  absent) admit everything the instance carries). Family: Wildcards
  + Attribute clean; AttributeGroup 14 = the parked moxml#522 set.

  cases (addB059/196c/197c, attO009/011) — filed moxml#529. THE
- REDEFINE-GROUP ROUND (2026-11-07): +2 ModelGroups (mgO006,
  mgO034; suite 4622->4624 = 98.46%, zero regressions, rspec
  green). index_redefine registered simpleType bodies
  (@redefined_simple_bodies) and attributeGroup bodies
  (@attribute_groups) but NOT group bodies — resolve_group walked
  the schemas and found the TARGET original (mgO006B's
  all(e1, e2?)) instead of the redefining body (choice(e1)), so
  foo's sequence(e1, group-ref) saw two e1s against the all's
  max-1 and false-positived occurrence bounds. The body IS the
  effective definition for every reference to the name (§4.2.2 —
  the same principle the simple-type round landed for stZ033).
  Group sentinels (schT redefine trio, groupG/H/J, idF/G engine
  legs) unchanged.

  STACK IS PINNED BACK to the known-good 1.9.406.0/0.6.2/0.8.161
- SKIP-WILDCARD-FIELD ROUND (2026-11-07): +1 IC (idZ015; suite
  4621->4622 = 98.42%, zero regressions, rspec green). THE LAST IC
  SINGLETON — the idK/idZ family is now CLEAN (all six roots fixed
  across the four rounds). An attribute admitted by a
  processContents=skip wildcard is NOT ASSESSED, so it supplies no
  identity-constraint field value: the field treats it as absent and
  a key whose fields do not all evaluate is violated (idZ015: foo's
  ##any skip anyAttribute + key field @bar; xmllint: "Not all fields
  of key identity-constraint evaluate to a node"). The skip check
  walks the selector node's declaration anyAttribute wildcards
  (own + content parts + attributeGroup members, depth 3) and the
  namespace constraint reads the attribute's URI from the MOXML
  element wrapper — xpath result attributes are ADAPTER objects
  (leptris ResultAttr carries no namespace). GOTCHA: the first
  implementation read node.namespace and CRASHED under leptris —
  the suite probe "passed" as CRASH-AS-INVALID, caught by writing
  the rule-level spec FIRST (rule_execution_error instead of the
  finding). Suite verdicts from crashes are not fixes; assert the
  finding code.

  (98.28% restored, zero regressions vs the 406 baseline). The
- IDREF-RESOLUTION ROUND (2026-11-07): +1 IC (idZ012; suite
  4620->4621 = 98.40%, zero regressions, rspec green). Every
  IDREF/IDREFS value must match an ID in the document (XSD 1.0
  §3.3.3) — the check did not exist at all. IdrefResolutionRule
  (identity category, root-scoped two-phase scan beside
  IdUniquenessRule) collects every document ID (element text +
  attributes), then checks IDREF/IDREFS values from instance
  attributes, element text, AND the declaration's fixed/default
  supply when the instance omits the attribute — a defaulted IDREFS
  still references (idZ012: drefs type="xs:IDREFS" default="abc"
  against a document with no ID). IDREFS tokenizes; every token must
  resolve; the two-phase order makes forward references valid.
  Remaining IC singleton: idZ015 (a skip-wildcard-governed attribute
  supplies no IC field value).

  407 wins ride again when #47 and #529 land. NET: no score
- ID-VALUE-CONSTRAINT ROUND (2026-11-07): +1 IC (idZ011; suite
  4619->4620 = 98.38%, zero regressions, rspec green). Value
  constraints (fixed/default) are FORBIDDEN on attribute declarations
  typed xs:ID or derived from it (XSD 1.0 §3.2.6) — the schema is
  uncompilable, so every instance reached is invalid regardless of
  instance use. The attribute rule's declaration-scoped step 1c
  checks the builtin-prefixed reference, ref-resolved declarations,
  and the inline/named restriction base chain (depth 6); the
  idZ011_a companion (xs:STRING default) stays clean. Family probes:
  Attribute 113/113 clean, AttributeGroup 14 = the parked moxml#522
  set unchanged. PROBE LESSON (repeat): single-process family probes
  CRAWL after ~50 engine-heavy cases (engine-state accumulation;
  enumeration order is unstable so the hang point moves) — the case
  runs alone in <1s; batched methodology or the full measure is the
  only reliable family signal at this scale. Remaining IC
  singletons: idZ012 (IDREFS default references no ID), idZ015 (a
  skip-wildcard-governed attribute supplies no IC field value).

  change; the pin protects the register.
- NON-SIMPLE-FIELD ROUND (2026-11-07): +2 IC (idK012, idZ010; suite
  4617->4619 = 98.36%, zero regressions, rspec green). An identity
  field takes a value only from a SIMPLE-typed node: a field hitting
  an element with element children (idK012's pid, complexContent
  restriction of anyType) or one DECLARED non-simple — complex
  content, or xsd:anyType as the typeless-local default (idZ010's
  A3/A22, the cross-namespace import shape) — previously contributed
  its concatenated text as a clean row. The rule consults the field's
  declaration via SchemaDefinitionResolver#field_declaration_simple:
  the IC owner's content model descends the raw selector path, the
  selector element's own type descends the raw field path (base
  chains included; refs resolve to the global declaration). THREE
  guards keep it sound: a resolvable xsi:type override governs the
  INSTANCE value space (idF-class overrides stay simple, idL090
  decimal/string fields untouched); unresolvable descents yield nil
  = no determination (the lenient path is untouched); unresolvable
  named types are simple only when builtin-prefixed. LESSON: the
  tri-state verdicts live in NON-predicate methods — rubocop -A
  rewrites `return nil` guards in `?`-methods to `return false`,
  which silently hardened the lenient path twice before the probes
  caught it. The remaining three IC singletons have DIFFERENT roots
  (next rounds): idZ011 (schema-side xs:ID value-constraint
  prohibition, §3.2.6), idZ012 (IDREFS default "abc" references no
  ID), idZ015 (a skip-wildcard-governed attribute supplies no IC
  field value).


- IC ANCESTOR-SCOPE ROUND (2026-11-05): +1 IC (idZ008; suite
  4614->4617 = 98.32% with the prefix-resolution and
  temporal-enumeration riders on main, zero regressions, rspec
  green). A keyref whose `refer` names a key declared on an
  ANCESTOR element resolved against an empty table — the
  collected-keys map reset per element (idZ008: the key KeyAAA on
  A, the keyref QQQ on the descendant A2, selector "."). The map
  now accumulates across the walk; instance document order
  guarantees ancestors process before descendants. The other five
  IC singletons (idK012, idZ010/011/012/015) have DIFFERENT roots
  (cross-namespace keyrefs, IDREF defaults) — next rounds. NOTE:
  the PREFIX-RESOLUTION round (+1, particlesQ032 via the 1131
  xmlns-declarations retention in lutaml-model 0.8.167 — pinned)
  is also on main; the score line carries both.

- SIMPLE-TYPE-CHILDREN ROUND (2026-11-05, third attempt — the first
  two regressed 15 at scale): +1 DataTypes (dtZ86723; suite
  4613->4614 = 98.25%, zero regressions, rspec green). A simple
  type has no element content: the builtin assessment reports
  children even when the lexical text is valid. THREE guards make
  it sound where the earlier attempts were not: xs:anyType
  overrides admit anything (isDefault072); unresolvable type
  REFERENCES arrive at the builtin path as BARE NAMES through the
  lenient fallback (resolve_element_type returns
  schema_element.type on miss) — only xs/xsd-prefixed names are
  builtin-typed, so the redefine-lenient tabletype class
  (idF/idG) never triggers. The full 19-case battery — including
  every case both earlier attempts regressed — passes. THE ROOT
  CAUSE DISCOVERY: the lenient string fallback meant every
  failed type resolution silently took the builtin path — the
  children check is the first consumer that had to distinguish.
- TEMPORAL-ENUMERATION ROUND (2026-11-05): +2 DataTypes (10->8,
  dateTime_enumeration005a/b; suite 4611->4613 = 98.23%, zero
  regressions, rspec green). Enumeration membership is a VALUE-space
  test (Appendix E): the element- and attribute-side enumeration
  checks now retry with INSTANT equality when the string compare
  misses — both sides must parse as date-times and denote the same
  instant (+00:00 equals Z). Unparseable forms never match, so the
  string compare stays authoritative for every non-temporal type.
  The 005a/b cases were orphaned legs of leptris-rs#27 (the engine
  side fixed; our Ruby enumeration check carried the same lexical
  comparison). ALSO UPSTREAM this round: three orphaned-leg
  evidence comments posted (leptris-rs#36 confirmed FIXED by 406
  and closed-out; #35 comment — stE050/stE055 fixed+empty root
  legs still firing; #29 comment — elemZ020 substitution binding
  still firing); the per-team remaining-issue inventory registered.
- ENGINE-406 RIDE ROUND (2026-11-04, owner "leptris is updated"):
  leptris 1.9.403.0 -> 1.9.406.0 (three rides). +19 (suite
  4592->4611 = 98.19%, rspec green): the FULL #35 wave (fixed-empty
  children, mixed=true, redefine-empty models, default-on-list),
  the #36 attribute leg (addB104, attO006), the #522 attgD class
  AND attJ018/O009/O011, schF1/P2 composed binding, stZ072.
  leptris-rs#36 and moxml#522 effective — Attribute family is CLEAN
  (0 remaining). OFFSET by 4 NEW regressions: attgC035/036/037/038
  — a redefine-body attributeGroup with the 4.2.2 self-ref hook
  plus an IMPORTED attributeGroup ref; the facade re-check misses
  the hook members (the Ruby walk resolves it) — evidence
  commented on moxml#522 (same root, new shape). REMAINING 85:
  Regex 22 (REGEX AUDIT 2026-11-05: ALL contested-highlight or
  crosstalk — reJ 14 + reS 3 + reDH7a are the bugzilla-4113/6901
  disputed families; reU6 + reT84 are FOUR-WAY vintage flip-flops
  in the meta (valid/invalid/valid/invalid-Unicode_4.0.0 — the
  harness takes the first); reT51 is the ASCII-vintage \d vs
  Unicode-Nd irreconcilable reading (bugzilla 13607 cousin);
  reT63 PASSES in isolation (batch-crosstalk artifact) — ZERO
  actionable Ruby work in Regex), AttributeGroup 14 (11 #522-thread +
  the 4 new attgC), SimpleType 11, DataTypes 10 (corners), IC 6
  (idK/idZ singletons), Particles 6, Schema 3 (schA1/D10 Ruby +
  schG2 #522), Wildcards 3, Element 2, ModelGroups 2, Errata10 1.
- MODEL-161 REFRESH ROUND (2026-11-03, owner "check all upstream"):
  lutaml-model 0.8.157 -> 0.8.161, lutaml-store 0.3.3 -> 0.3.8,
  yeptris 0.6.56.1 -> 0.6.59.1 (leptris 1.9.403 and moxml 0.6.2
  already current). The train carries the lutaml-model#1087 fix:
  unresolvable include/import/redefine schemaLocations now WARN and
  assemble without the referenced components — anyURI_a001/a002 and
  schD7/schG8 flip (+4; Schema 7->5, DataTypes 12->10). ALL FILINGS
  CLOSED upstream: leptris-rs #25-29+#35, leptris#1936, moxml#510,
  lutaml-model#1087. Suite 4592/4696 = 97.79%, zero regressions,
  rspec green. STILL PENDING UPSTREAM: the leptris #35 wave fixes
  ride on libleptris 1.9.404 — the Ruby gem publish has not shipped
  yet (~+15 when it lands). REMAINING (104): Regex 22 (engine-bound
  dialect), IC 13 (idF/G redefine-empty = leptris-rs#35 sub 3;
  idK/idZ singletons), SimpleType 12 (stZ072 = #35 sub 4; stE fixed
  -empty children = #35 sub 1; stZ073b/ba Ruby), Additional 11
  (isDefault fixed-children = #35 sub 1), AttributeGroup 11
  (moxml#510 thread), DataTypes 10 (corners), Particles 6, Schema 5
  (schA1/D10/F2 Ruby + F1/G2/P2 #510), Attribute 4 (J018 #510;
  O006/O009/O011), Wildcards 3, ComplexType 2 (ctA033/035 = #35 sub
  2), Element 2, ModelGroups 2, Errata10 1.
- ENGINE-403 REFRESH ROUND (2026-11-03, net zero at 4588 = 97.7%):
  leptris 1.9.402.0 -> 1.9.403.0 (the ride that closed #1936 and the
  rs#25-29 wave — 17 suite cases FIXED, exactly our filings:
  fixed-empty elements, nilled-content, "-0", xsi:type override,
  dateTime enumeration, reZ/reK88 char-reference legs, schG7).
  OFFSET by 17 NEW regressions, filed leptris-rs#35 in four
  subclasses: (1) fixed+empty CHILD elements still flagged
  (isDefault005/006/025/026/060_1 — #25 incomplete, the child path
  was missed); (2) mixed="true" on a particle-less complexType
  rejects text (ctA033/ctA035); (3) xs:redefine composition compiles
  to an EMPTY content model (idF025/033/034, idG018/019/027/028 —
  the redefined body particles are lost); (4) default-supplied
  content on an empty list-typed element (stZ072). stZ073b/ba
  flipped engine-silent (Ruby queue). The attributes-any runner
  fixture carried a stray text node against an empty content model —
  fixed (the 403 strictness is spec-correct there).

- REGEX SEMANTICS ROUND (2026-10-31, PR #208): \w/\W now carry their
  Appendix F complements (\w = [^\p{P}\p{Z}\p{C}], class interiors
  via the exact positive partition L/M/N/S), \I/\C complements added
  (reQ class), and \d carries the Unicode-3.1 legacy Nd set
  (U+1369-U+1371, demoted to No in 4.0.1 — the suite's Unicode-4.0
  expectations keep them, bugzilla 13607; the engine's \d vintage is
  upstream). The class-emitter now hyphen-escapes literals per
  F.1.1 (a '-' after a completed range, at the edges, or before ']')
  — the recurring "character class has '-' without escape" Ruby
  warning is dead at the root. Regex 59 → 30, all engine-bound.
- FACADE-SILENCE ROUND (2026-10-31, dep refresh): lockfile moxml
  0.5.175 → 0.5.177 (its #513 makes the strict re-check silent on
  composed schemas — the moxml#510 fix) + lutaml-model 0.8.147 →
  0.8.148 (+ yeptris 0.6.51 ride; leptris stays 1.9.394.0 — 1.9.395
  is a UTF-8 performance release, not yet resolving in the lockfile).
  +41 cases at once, zero regressions: Wildcards 26→3, Schema 23→14,
  ComplexType 10→4, Element 5→4. Upstream follow-ups posted: moxml
  #510 comment (ctE019 attribute re-check + addB116 substitution
  admission still fire on composed schemas), leptris#1926 comment
  (idG024 joins the redefine tally, 6 cases).
- IC VALUE-SPACE ROUND (2026-10-30, PR #205): identity field keys are
  tagged with their value-space FAMILY — decimal + integer derivatives
  share one space (idL090 holds), float/double and boolean are DISJOINT
  primitives, so identical lexicals in disjoint spaces are distinct
  identities (idF012 boolean-1 vs decimal-1, idF013 float vs decimal,
  idF014 float vs unsignedByte; the instance xsi:type anchors the
  space even when it names a built-in). The ENGINE duplicate findings
  for constraints the Ruby rule evaluated clean are arbitrated out
  after the identity pass (the engine unique check is lexical-only);
  blast-radius scan: exactly ONE engine-decided IC case exists
  (idG006) and its finding is missing-field-shaped, not
  duplicate-shaped, so the arbitration touches nothing. IC 30 → 27.
- ENGINE REFRESH ROUND (2026-10-30): lockfile leptris 1.9.390.3 →
  1.9.394.0 (engine train: xs:override base chase leptris#1913,
  strict-wildcard admission across sets leptris#1920, binding floor
  1.9.386). attMa003/004 flip valid; ctE019 REGRESSED on the refresh —
  triaged as the facade SchemaRules single-document-source blind spot
  (moxml#510, evidence comment posted), not a Ruby-side defect. The
  wildcard-admission class did NOT flip with the engine fix because
  the facade re-check (lib/moxml/xsd/schema_rules.rb) still reads one
  schema source — moxml#510 tracks the fix shape (set-wide declaration
  index, or defer to the engine's admission).
- ENGINE SET ROUND (2026-10-30, PR #203): EngineContext compiles all
  file-backed schemas as ONE schema set via Context#xsd_set (moxml
  #487; lockfile rides 0.5.175) when every document compiled cleanly
  per-file — cross-document components (substitution members, addB132)
  become engine-visible. ENGINE-STABILITY LESSON: a failed native
  compile POISONS the engine's state — repeated failures abort a later
  validation with SIGABRT (elemO001 after 3+ failed dtZ compiles);
  failed set attempts per case must never stack, so the set is only
  attempted when per-file compiles are all clean, and failed handles
  are released (release alone is NOT enough — the poison survives it).
  Broken schemas keep exactly the per-file inertness of the old path.
  Also: fixed content checked on TYPE-LESS (implicit anyType) and
  COMPLEX-TYPED elements (isDefault070/077 short-circuited before the
  check), and an undeclared root with a RESOLVABLE xsi:type is
  assessed against that type instead of rejected (addB187). Filing:
  leptris#1920 (wildcard admission across set documents).
- PATTERN ROUND (2026-10-30, PR #200): same-step pattern facets are
  ALTERNATIVES (XSD Part 2 §4.3.4.4) in both the element and attribute
  rules — p16/p17/p20; `XmlElement#text_content` now returns raw
  character data, with emptiness a stripped check at the consumers, so
  a lone newline matches `[\n]` (reG11/reG13). Regex 69→59, +10 net,
  no family regressions (before/after list diff).
- IC CRASH ROUND (2026-10-30, PR #201): the xsi:type local-name
  lookup in `field_declared_type` ran `match?` on the nil result of
  splitting an empty string, so every identity-constraints pass over a
  document whose field nodes carry no xsi:type aborted with
  rule_execution_error — 94 IdentityConstraint cases (every idF/idG
  element-field case). Guarded; IC back to 198/228 (30 failures). The
  interim 93.9% register predates the crash scan, so its IC=30 number
  described code before this regression, not after it.
- IC ROUND (2026-10-28): (a) prefixed WILDCARD selector steps
  (`.//myNS:*`) now translate to namespace-uri() tests — they slipped
  through the earlier adaptation untouched and the key never built
  (idL085); (b) the zero-occurrence guards crashed on
  maxOccurs="unbounded" (parse yields a Symbol, `.zero?` raised) —
  every schema with an unbounded container turned the occurrence rule
  into a rule_execution_error, a live false-reject class since the
  guards landed; (c) numeric-typed key fields canonicalize to actual
  NUMBERS — decimal 1 == integer 1 stays unified, and neither equals
  the string "1" (cross-space distinctness, idL090); both keyref
  sides canonicalize identically; (d) for xs:KEY a selected node
  whose fields do not all evaluate is an error
  (key_field_absent_violation, xmllint-arbitrated), uniques/keyrefs
  keep the skip.
- ATTRIBUTE TYPE VALIDATION (2026-10-28): validate_attribute_type was
  a stub — attribute values were never checked. Now: built-in lexical
  via the engine table (lax without an engine), restriction facets
  (enumeration, pattern, length family, ranges through the shared
  ValueSpace keys — numeric/duration/temporal), list items, unions
  (all-members-fail). +3 net suite (Additional 44→41). Remaining
  Attribute classes: attributeGroup-in-restriction shapes (attLb —
  aga1-style refs unreached), use=/default under-detections (attMb),
  engine attribute-lexical false rejections (attO — moxml queue)

## The 1.1-scope expansion round (2026-11-26, #295 resolved)

DISCOVERY: the harness enumeration (`Dir[*Meta/*.xml]`) matched ONLY
msMeta — every other contributor ships `.testSet` files. The pinned
snapshot already carried the FULL official suite (26,271 cases):
nist 19,217, saxon 929, sun 929, ibm 423, wg 48, boeing 12, oracle 17.
Upstream xsdtests has not moved past the pin (7bc3365 is the latest
commit) — no bump needed; the glob was the gap. The suite metadata
carries almost no version tags (26,250/26,271 unversioned): the 1.1
organization lives in XSD1_1TestCategories.xml, not the per-case
`<expected version>` entries.

OWNER DECISION (#295): activate the 1.1 reading only — saxon + ibm
join the 1.1 enumeration (4,696 → 6,048 cases); the 1.0 ledger stays
ms-only (byte-identical, verified 4669/4696 zero-drift after the
round's code changes). The full-suite expansion is a separate
owner-gated decision (#297).

MEASURE: 1.0 = 4669/4696 (unchanged, byte-stable); 1.1 = **5561/6048
(91.95%), 487 failures**, baseline committed at baseline/w3c_ledger_11.json
(nightly ledger.yml now measures and checks both readings).

ATTRIBUTION of the 487:
- lutaml-model-gated ~160: assert/CTA/openContent dropped at parse —
  FILED lutaml-model#1203; the 1.1 scoreboard rows activate when the
  constructs survive a parse (the engine tier evaluates them today
  when fed raw strings — the #556 acceptance).
- override resolution ~30: our pipeline feeds single documents; the
  engine's xsd_set path resolves xs:override — set-composition wiring
  is ours to design.
- our-stack queue ~330: FILED #298 (saxon Wild 64, Id/idIDREF 66,
  precisionDecimal 24, 1.1 datetime/timezone semantics ~30, assorted
  ~80). Deep per-family triage is that issue's round.

CRASH FIX (cyclic derivation): the ibm sets' cyclic extension chains
(A extends B extends A) blew the attribute walks — SystemStackError is
not a StandardError, so one batch subprocess DIED (batch 00300,
discovered via the 5998-vs-6048 case-count gap). Guards (identity-keyed
seen sets, compare_by_identity per the model-object-key rule) added to
collect_schema_attributes and collect_any_attribute;
spec/lutaml/xsd/validation/cyclic_derivation_spec.rb pins the
no-crash property. Byte-neutral on the 1.0 ledger.

RUNNER: conformance:w3c:run now SHARDS the batch subprocesses
(W3C_JOBS, default 8; the measure dropped ~1.5h → ~15 min locally).
Same batch files, same JSON semantics — the ledger rerun path threads
the reading's version now (LEDGER_VERSION on generate/check).


## The upstream-delivery ride (2026-11-26): 159 wins, zero regressions

THE RIDE THE 1.1 CAMPAIGN WAITED FOR: moxml#579 (CTA/openContent
evaluation) and lutaml-model#1203 (the 1.1 constructs dropped at
parse) SHIPPED the same day — moxml 0.6.19 + leptris 1.9.446 +
lutaml-model 0.8.185 adopted after the ride battery (39/39).

- 1.0 ledger: 4669/4696, BYTE-STABLE (zero wins/regressions).
- 1.1 ledger: 5561 → **5688/6048 (94.06%)** — 159 wins, zero
  regressions, baseline regenerated. Families: assertions 39
  (Assert 25, assert 7, assertion 7 — the constructs now flow
  through the model to the engine), precisionDecimal 19, idIDREF 29,
  openContent+Open 14, timezone semantics 15 (Zone 11,
  explicitTimezone 4), VC/vc 11. The #298 triage queue SHRINKS by
  the upstream-resolved families; the remaining 360 are its
  re-scoped surface.
- The lutaml-model floor raise (0.8.156 → 0.8.178, release 1.2.121)
  stays valid; the lockfile rides 0.8.185 within the constraint.

## The model-0.8.187 ride + the full upstream sweep (2026-11-27)

lutaml-model#1215 (OpenContent.any) and #1216 (simpleType assertion)
SHIPPED overnight in 0.8.186/187 — the lockfile rides 0.8.187 +
leptris 1.9.448 (battery 39/39; 1.0 byte-stable; 1.1 5688/6048
zero-drift — conformance-neutral: the flips wait on the evaluation
legs).

THE CLASSIFICATION SWEEP (engine-direct vs pipeline, per family over
the remaining 360): engine-gated filed in one round — moxml#585
(simple-type assertion evaluation), #587 (asserts on recursive
element refs, the assert020 class), #588 (fixed-value attribute
false-rejects through attributeGroup refs, simple001), #589
(xsd:dateTimeStamp semantics, d3_4_28), #590 (xs:override on the
xsd_set composition path, over001); model-gated filed —
lutaml-model#1221 (wildcard notNamespace/notQName, 51 Wild cases),
#1222 (vc:minVersion/maxVersion drop at parse — the roundtrip erases
the 1.1 dialect; gates the CTA family and the openContent lane's
engine compilation even with #1215's any now present).

OURS (the remaining our-stack surface of #298): Id 36, Zone,
PDecimal remainder, Override wiring (set-composition), the 10 named
Wild cases (lax resolution + all-compositor), halves of
Complex/All/XmlVersions/VC, Regex_w3c 22 (contested carryovers).

## The wildcard-claim binding fix (2026-11-27)

THE LAX-RESOLUTION ROUND, first fix: a child the content matcher
claimed for a WILDCARD now assesses against its RESOLVED GLOBAL
declaration instead of the parent content model's same-named
positional particle (which never claimed it — wild063's shape: lax
##local wildcard, global e=positiveInteger, local e=integer; the
third e assessed integer and passed -12). The claims machinery now
gates the positional binding in the engine dispatch
(wildcard_claimed_child?).

- 1.0 ledger: 4669/4696 BYTE-STABLE (zero wins/regressions).
- 1.1 ledger: 5688 → **5698/6048 (94.22%)** — 14 wins, zero
  regressions; baseline regenerated.
- Filed on the way: moxml#594 (same-named global/local declarations
  collapse to one engine binding — the engine tier's automaton
  false-rejects valid locals; pre-existing, separate from this fix).
- The Wild remainder is DEEP 1.1 machinery: wild068's own comment
  names it — the dynamic EDT check (Element Delegation Table,
  wildcard assessment across type hierarchies). wild068/wild073/
  wild101-104 = the next design round, not patches.

## The 2026-11-30 wave ride: PIN BACK on leptris, ADOPT the rest (2026-11-30)

The upstream wave closed ALL EIGHT of our filings (moxml #585/#587/
#588/#589/#590/#594 in 0.6.20-0.6.29; lutaml-model #1221/#1222 in
0.8.188-0.8.195) and shipped ten moxml releases. The ride battery
EARNED ITS KEEP: the full-latest train (moxml 0.6.29 + model 0.8.195
+ leptris 1.9.456) FAILED the battery — elemT058/elemT071
(block="restriction" substitution) false-rejected. BISECTED: the
regression is leptris 1.9.449-456 ALONE (0.6.29 + 0.8.195 + leptris
1.9.448 = 39/39 ADOPT). Filed leptris-rs#92; the dev Gemfile pins
leptris 1.9.448.0 until the fix ships.

MEASURE (reconciled): 1.0 = 4669/4696 byte-stable; 1.1 = 5698/6048
— the wave is CONFORMANCE-NEUTRAL on our ledger (the fixes targeted
internals the suite surface does not score; cta0001.n01 verified
engine-direct still silent on 0.6.29). The vc:minVersion roundtrip
preservation (#1222) verified working on 0.8.195.

PROCESS NOTES: (a) chained ledger:checks RACE their own measure's
straggler writes — reconcile batch totals before reading ANY
verdict; (b) pinning a gitignored lockfile by regex gsub CORRUPTED
it (repeated-match appends) — the clean path is a temporary Gemfile
pin + rm Gemfile.lock + fresh resolve + Gemfile revert; (c) leptris
lives at leptris/leptris-rs, not lutaml/leptris.

## The ID-uniqueness round (2026-11-30): 18 wins, zero regressions

The Id family's biggest shape, fixed: (a) the IdUniquenessRule's
attribute collection read only top-level type.attribute — ID
attributes declared in DERIVATION BODIES (id001's id-one/id-two in a
simpleContent extension) were invisible; (b) the uniqueness registry
is now KIND-AWARE per the suite's arbitrated line: several ID
ATTRIBUTES on one element sharing a value are the same assignment
(id001.v01 is clean), while an attribute ID colliding with the
element-content ID of the same element is a violation (the idI
family), as is the same value on a different node. The existing
idI/elemZ016 specs pin the cross-kind line.

- 1.0 ledger: 4669/4696 BYTE-STABLE.
- 1.1 ledger: 5698 → **5712/6048 (94.45%)** — 18 wins, zero
  regressions; baseline regenerated.
- The Id remainder (33): deeper shapes (id004+ element-content IDs,
  keyref scopes) — the next triage round.
- Also filed: moxml#622 (CTA follow-up — multiple alternatives with
  a union-typed selector still silent on 0.6.29; the closed #579
  covered only the minimal shape).

## The full-1.1 ride (2026-12-01): 113 wins, one honest trade

The upstream claim ("full XSD 1.1 support") rode and VERIFIED:
moxml 0.6.30 + leptris 1.9.457 + lutaml-model 0.8.195 (all pins
lifted; battery 39/39 — the elemT058/071 block regression of
leptris 449-456 is FIXED in 457).

- **1.1 ledger: 5712 → 5810/6048 (96.06%) — 113 wins, zero
  regressions.** Baseline regenerated.
- **1.0 ledger: 4669 → 4656/4696 — 14 regressions**, all one class:
  addB034.v/addB136.v attribute-prohibition false-rejects. BISECTED
  to **leptris 1.9.457** (the same release that fixed the block
  regression; moxml 0.6.30 exonerated by the train matrix — my
  moxml#624 filing corrected and closed; the real filing is
  leptris-rs#97). The trade (113 wins for 14 filed regressions) is
  accepted; both baselines regenerated.
- moxml#622 (CTA multiple-alternative) remains open upstream.

## The our-stack round: the Simple family (2026-12-01)

"Fix all remaining issues" — the our-stack surface by tractability,
starting with Simple (7/7 FIXED, three semantics):

- **Value-space comparisons**: numeric_key learned the XSD infinity
  spellings (INF ≡ +INF — Ruby's Float() does not parse them); the
  attribute fixed check falls back to value-space keys
  (facet_key per domain); enumerations gained numeric membership
  (9.9900e0 ≡ 9.99 in the double space — simple001/002/022).
- **Pattern after whitespace**: the derivation chain's whiteSpace
  facet normalizes the value before pattern matching (simple085's
  collapse-declared union member) — facet_value reused (the length
  machinery already had the normalization).
- **XSD 1.1 §3.13.3 union-subtype substitutability**: xsi:type over
  a union subtype — transitive_union walks the restriction base
  chain; a FLATTENED membership with no unions (recursive members
  flatten, seen-set) is substitutable by ANY type (simple012/016/
  050). The cover gate needed !BUILTIN_ANCESTORS.key?(declared) —
  the ancestors table answers for builtin declared names only.

- 1.0: 4656 → 4658/4696 (+2 benign drift, zero regressions);
  1.1: 5810 → **5817/6048 (96.19%)** — both baselines regenerated.
- The our-stack surface continues: Zone 6, VC 6, PDecimal 5,
  Id 33, Override wiring 20, the EDT design round 16.

## The Zone family round + the ledger-correction (2026-12-01)

Zone 6/6 FIXED (keyref value-space equality + temporal enumeration
membership — three semantics):

- **Derived durations join the duration family**: value_space_family
  resolves xs:yearMonthDuration/xs:dayTimeDuration (XSD 1.1 duration
  derivatives — the Zone keyref fields declare them), so P28M ≡
  P2Y4M and P1DT5H ≡ PT29H0M0.000S match as DurationKeys
  (months+seconds, Appendix E) — zone301/zone302.
- **Keyref instant keys for temporal fields**: value_key maps
  :temporal fields to DateTime instants (time-of-day modulo 24h for
  xs:time), so 05:00:00+05:00 ≡ 00:00:00Z ≡ 24:00:00Z as keyref
  keys (zone206) — IdentityConstraintsRule now includes ValueSpace.
- **Temporal enumeration membership by calendar key**: the
  matcher (previously DateTime.parse-only — gYearMonth does not
  parse) compares facet_key(:temporal) pairs gated on the temporal
  domain: 0000-06+00:00 ≡ 0000-06Z and the year-zero sign
  -0000-02 ≡ 0000-02 (zone202).

### The ledger correction: phantom wins unwound

The committed baselines from the 2026-11-26 ride onward were
generated from raced batch dirs and carried DUPLICATE failure
entries (1.1: 231 entries/186 unique; 1.0: 38/28). The duplicate
arithmetic overstated `passed` AND hid whole families: idIDREF 29,
XmlVersions 11-13 and openContent 9 were recorded as ride-era wins
but NEVER passed on any train — idIDREF's IBM schemas are UTF-16
(no engine tier parses them; the ride train fails the same parse
today), XmlVersions are XML 1.1 documents, openContent is the
mode="suffix" lane (moxml#625 still open). archaeology: the last
COHERENT ledger is the saxon+ibm activation commit (7856e87, 487
unique); every later one carries duplicates.

- **1.0: 4659/4696** (37 unique failures — 9 surface now vs the
  corrupt set: attZ001/002 prohibited-attribute+anyAttribute,
  attP031, idL038/048/082/085/088, stE069 fixed+union-gYearMonth;
  verified failing at the pre-Simple commit — pre-existing train
  drift, not Simple-round damage).
- **1.1: 5767/6048 (95.36%)** (281 unique failures — Zone 0).
- Guard added: ledger:generate refuses incoherent batch dirs
  (duplicate failure names, totals off the live case count).
- The measure's batch children now pin the bundler env explicitly.
- Queue additions: UTF-16 schema/instance support (idIDREF 27+,
  engine-parse gap — candidate upstream filing), XML 1.1 document
  parsing (XmlVersions 11), attZ prohibited-attribute family,
  idL08x identity shapes, stE069 (fixed + union gYearMonth),
  plus the carried our-stack surface: VC 6, PDecimal 5, Id 33,
  Override wiring 20, the EDT design round 16.
- Pending ride: moxml 0.6.31 (2026-12-01) + lutaml-model 0.8.196
  are published; both read 1.0-neutral (identical failure profile);
  the battery gates the adoption.

## The VC + PDecimal round (2026-12-01)

15 wins, ZERO regressions (1.1: 5767 → **5784/6048 = 95.62%**;
1.0 byte-stable 4659/4696). Five semantics:

- **Document-level conditional inclusion** (§4.2): VersionInclusion
  filters a repository's root documents whose vc:minVersion/vc:
  maxVersion condition fails (vc006's maxVersion="0.9" drops the
  document AND its include directives — the root is undeclared).
  Component-level vc:* (typeAvailable/typeUnavailable/facet*)
  remains MODEL-GATED: Attribute/Element declarations do not map
  the vc namespace — filed lutaml-model#1281 (with the
  minScale/maxScale gap).
- **precisionDecimal enters the value spaces**: lexical (decimal
  forms + INF/+INF/-INF/NaN), NUMERIC_BUILTINS + BUILTIN_ANCESTORS
  (the :decimal family), attribute range/enumeration compare
  arbitrary-precision via BigDecimal keys (Float rounds
  -4.999999999999999999999 to exactly -5.0 — pdecimal003/005;
  -0.0 ≡ 0.0, 1e0 ≡ 1.0 in enumerations — pdecimal006), and
  pattern facets apply the collapse whitespace first (pdecimal007).
- **Unprefixed builtin names are builtin references**: IBM-style
  schemas bind the default xmlns to the XSD namespace —
  lexical_answer canonicalizes unprefixed builtin names (v17's
  memberTypes="precisionDecimal string"), still deferring
  non-builtin names to the engine.
- **totalDigits/fractionDigits facets landed** (the facets/
  registry was orphaned, nothing consumed it): exponent-normalized
  digit layout — leading zeros never count (1.234e-20 → 4),
  trailing fractional zeros do (200.00 → 5, 0.000000 → 1);
  ii01a's -899.990e2 → 6 digits past totalDigits=5.
- **1.1 duration derivative lexicals** (yearMonthDuration/
  dayTimeDuration): months-only / days+time-only patterns answer
  in our own table (d3_4_26/27ii06: P12Y34M13D carries days,
  --P45Y23M is a double-minus); the INLINE union member branch
  now gates the base lexical FIRST, excluding only that member
  (idK015: 'small' fails positiveInteger but matches NMTOKEN).

Side wins from the same semantics: CTA 3 (cta0018/0019/0022),
allGroup s3_3_6v04, dateTimeStamp d3_4_28v04,
restrictionOfComplexTypes s3_4_6v04. MODEL-GATED remainder:
vc011/012/014/021/022 (component vc:*) + d3_3_4ii01bi
(minScale/maxScale) — all filed as lutaml-model#1281; they ride
when it ships.

## The Id remainder round (2026-12-02)

34 wins, ZERO regressions (1.0: 4659 → **4664/4696**; 1.1: 5784 →
**5812/6048 = 95.75%**, coherent failure set 264 → **236**). The
UTF-16 boundary decode + the ID/identity semantics close most of
the saxonData/Id family:

- **XML declaration boundary** (Utf/XmlEncoding): XmlEncoding.decode
  BOM-sniffs UTF-16LE/BE (and strips a UTF-8 BOM) at every entry —
  Lutaml::Xsd.parse, the harness reads, ValidationJob — so IBM
  UTF-16-encoded schemas/instances now parse (idIDREF v01/v02/…
  ×17, id016's UTF-16 pair). The engine stays additively silent on
  UTF-16 (per-file compile failure → inert); the Ruby rules are
  authoritative there.
- **XSD 1.1 ID confinement** (id003/id001/elemZ016 class): 1.0 keeps
  document-wide uniqueness; 1.1 relaxes it to per-element
  NEIGHBORHOODS — an element's own ID attributes plus the ID-typed
  text of its direct children, and a value may live in exactly ONE
  neighborhood (id003.v01: two <id>zzz</id> under one node + an
  id-one="aaa" attribute beside an <id>aaa</id> child are clean;
  the same value under a sibling node violates — id003.n01/.n02).
  The dialect reaches the rule through ValidationConfiguration
  (new XSD_11 constant) wired by the ValidationJob.
- **fixed/default on xs:ID are legal declarations in BOTH dialects**
  (id011/id010): the attribute rule's "ID cannot carry a value
  constraint" check is gone (idZ011's schema is valid — its
  instance violates via the maxOccurs="2" fixed-supplied duplicate);
  an absent ID attribute now supplies fixed as well as default
  (both uniqueness rules + the IDREF collector). A value that
  differs from the fixed ID is the ordinary fixed mismatch
  (id011.n01).
- **Key field presence is ours now** (idG006/idL085/087/089): an
  empty-content element field is a PRESENT-BUT-EMPTY key value —
  fatal for xs:key ("empty field value"), a normal row for
  xs:unique (idF018's two nil'd uids duplicate); genuinely absent
  fields violate keys unless the field's PREFIX resolves outside
  the constraint's scope, judged against the SCHEMA DOCUMENT's own
  bindings (resolver now exposes its documents; idG029's
  foreign-bound fooNS: drops the row, idL087's target-bound myNS:
  violates). The engine's missing-field findings arbitrate out for
  constraints the Ruby rule evaluated — its namespace-wildcard
  field evaluation misses them (idL038/048/082/088).
- **The ledger regeneration guard proved itself**: the 1.1 measure
  carried a resurrected stale shard (raced straggler of the
  previous run) that duplicated 3 failure names — the coherence
  check caught it and the shard was re-measured before the
  baseline landed.

MODEL-GATED remainder (2): Id/id040/id043 — `ref` on
xs:unique/xs:key (constraint by reference, XSD 1.1 §3.11.2) is
unmapped in the Key/Unique/Keyref models; filed lutaml-model#1285
(same surface as #1281).

## The upstream-delivery ride (2026-12-02): the five gates close

16 wins, ZERO regressions (1.0: 4664 → **4667/4696 = 29 failures**;
1.1: 5812 → **5824/6048 = 95.77%**, true failures 236 → **224**).
Train: moxml 0.6.32 + lutaml-model 0.8.197 + leptris 1.9.458. ALL
FIVE gating filings CLOSED upstream: moxml#585 (assertion
evaluation — 10 d3_3_15 assertion cases flip), #590 (override
composition), #622 (CTA multi-alternative), #625 (openContent
suffix), leptris-rs#97 (the 1.9.457 prohibition regression —
addB034/addB136 + attZ002 flip in both suites). NOTE: the #590/
#622/#625 closures did NOT flip their families this ride — the
fixes either postdate 0.6.32 or need our-side composition work;
the next classification sweep re-diffs those families against the
filings' legs (the closed-issue re-diff discipline).

## The ledger name-merge (2026-12-02)

The second incoherent 1.1 batch dir (3 duplicate failure names,
again the assert trio, again across two shards) exposed the
mechanism: a shard whose enumeration drifts tiles a DIFFERENT
50-case window under the same offset — summing file totals then
double-counts overlap and hides the displaced cases. Fixes:

- `W3CSuite.cases` sorts the final list by name — deterministic
  shard tiling across children.
- Each batch file now carries the shard's full case-NAME list;
  `Ledger.merge_by_name` aggregates verdicts per case (same-
  verdict duplicates coalesce, conflicting verdicts refuse
  regeneration), and `regenerate!`/`compare` compute passed/total
  from the name union, not file-total sums.
- Consequence: the old 236-failure 1.1 figure was itself partially
  phantom — the true coherent count is 224. The offsets changed
  (sort order), so the committed failure lists re-tile; both
  baselines regenerated and check clean.

## The Wild/identity round (2026-12-02): skip-exclusion + all-member loops

13 wins, ZERO regressions (1.0 stable 4667/4696; 1.1: 5824 →
**5837/6048 = 96.51%**, failures 224 → 211). The "EDT design
round" (wild068/073/101-104) dissolved under probing into three
concrete items:

- **Identity selectors exclude skip-wildcard subtrees** (6 wins:
  wild101.v2/v3, wild102.v3, wild103.v2/v3, wild104.v3): a node
  inside a skip-wildcard subtree is not assessed, so an
  identity-constraint selector does not select it — it
  contributes NO row (the wrapper's skipped note carries no key,
  and its duplicate id is not a row). The walk climbs the
  ancestor chain checking each edge: a skip wildcard in the
  parent's content model admitting the child's namespace, and no
  element particle in that model claiming the child (a
  particle-claimed child is assessed regardless). Class-keyed
  container member map — Sequence/Choice carry no `all`, All
  carries only `element` (see below).
- **All members repeat inside one occurrence** (all001/002/004 +
  the dormant wild073 leg): XSD 1.1 dropped the 1.0 per-member
  maxOccurs=1 cap — an all member with a bounded repeat or an
  unbounded wildcard loops on its post-consumption bitmask state
  (wild073's skip-any is the absorbing slot for everything the
  named particles did not take).
- **wild073 is model-gated**: lutaml-model's All maps NO xs:any
  member (XSD 1.1 permits wildcards in all) — filed
  lutaml-model#1287; the loop machinery above is the consumer
  waiting for it. wild068 passes on the current train untouched.

Model-gated filing ledger: #1281 (component vc:* + minScale/
maxScale), #1285 (identity-constraint `ref`), #1286 (xs:override
— Override/* 20 cases), #1287 (All.any — wild073). Upstream:
moxml#632 (CTA false "selected xs:error", 3 cases); CTA 9 + Open
44 ride moxml 0.6.33 (#622/#625 closed seconds after the 0.6.32
publish).

## The 0.6.34 / 0.8.198 ride (2026-12-03): all four model filings land

9 wins, ZERO regressions (1.0 byte-stable 4667/4696; 1.1: 5837 →
**5846/6048 = 96.66%**, failures 211 → 202). Train: moxml 0.6.34 +
lutaml-model 0.8.198 (leptris 1.9.458 unchanged).

- **All.any landed** (#1287): the NFA's all-member loops consume
  the new member directly — wild073 ×3 + wild072.v1 flip with ZERO
  wiring; allGroup s3_3_6 + restrictionOfComplexTypes ride along.
- **xs:override / IC `ref` / component vc:* / minScale mappings
  landed** (#1281/#1285/#1286) but their families do NOT flip on
  the ride — they need OUR consumer wiring (override application
  in assembly, ref-resolution in IdentityConstraintsRule,
  component-level VersionInclusion, scale-facet consumers). Four
  wiring rounds queued: Override 20, Id 2, VC 6.
- **The CTA/openContent fixes (#622/#625) did NOT flip their
  families on 0.6.33/0.6.34 either** — 53 cases stay; re-probe
  needed (the closures may be partial or the fixes need a leptris
  bump). moxml#632 (CTA false positive ×3) still open.
- **Harness hardening**: `rescue StandardError` let a
  SystemStackError (over023's mutual xs:override cycle, 0.8.198's
  unguarded chase — filed lutaml-model#1299) kill a whole shard:
  50 cases went unmeasured and masqueraded as 5 fake "Override
  wins" in the first reconciliation. The measure now rescues
  SystemStackError per case (an unassessable expected-valid case
  counts as a failure, never as a hole). LESSON: a shard-count
  mismatch (6048 → 5998 measured) is the tell — always check the
  measured total against the live count before trusting wins.

## The lutaml 0.12 stack migration + the mega-ride (2026-12-12)

50 wins, ZERO regressions (1.0 stable at 4667/4696; 1.1: 5846 →
**5888/6048 = 97.40%**, failures 202 → 160). The dependency line
moves to the CONSOLIDATED lutaml gem: gemspec `lutaml ~> 0.12.0`
(lutaml-model is gone from our dependency surface — its code ships
inside lutaml at 0.12); `require "lutaml"` is the single entry
(the model classes and Lutaml::Xml::Schema::Xsd all resolve from
it — the piecemeal `require "lutaml/model"` /
`require "lutaml/xml/schema/xsd"` lines are consolidated). Local
train: lutaml 0.12.5 + moxml 0.6.47 (13 releases) + leptris
1.9.468 (10 releases) — the biggest jump adopted without a pin
back:

- **openContent 28** (Open 24 + openContent 4) — the moxml
  #622/#625-lineage fixes + the leptris wave.
- **XmlVersions 7** — the XML 1.1 document family flips: the new
  train PARSES XML 1.1 documents (previously unparseable on every
  train, verified across 0.6.19/0.6.30/0.6.31).
- **idIDREF 11 + Wild 9 + CTA 2 + xpathDefaultNS 1** — engine
  wave + rides on our value-space/ID machinery.

Dependency notes: `lutaml-store` stays a separate gem (lutaml
0.12.x does not bundle it); historical `lutaml-model 0.8.x`
provenance comments in lib/ are accurate history, not stale
references. gemspec floors unchanged where already satisfied:
`lutaml ~> 0.12.0`, `moxml ~> 0.6.0`, `lutaml-store ~> 0.3`.

## The lutaml 0.12 stack migration + the mega-ride (2026-12-12)

50 wins, 4 net-new baseline failures (1.0 stable at 4667/4696; 1.1:
5846 → **5892/6048 = 97.42%**, failures 202 → 156). The dependency
line moves to the CONSOLIDATED lutaml gem — `require "lutaml"` is
the single entry (the model classes and Lutaml::Xml::Schema::Xsd
resolve from it; the piecemeal `require "lutaml/model"` /
`require "lutaml/xml/schema/xsd"` lines are consolidated; the
gemspec already declared `lutaml ~> 0.12.0`). Local train: lutaml
0.12.5 + moxml 0.6.47 (13 releases) + leptris 1.9.468 (10
releases) — adopted after a private-dir battery (the shared tmp/
measure dirs are raced by concurrent sessions — see the ledger
note below):

- **openContent 28** (Open 24 + openContent 4) — the moxml
  #622/#625 lineage + the leptris wave.
- **XmlVersions 7 → net +5** — the XML 1.1 document family now
  PARSES (previously unparseable on every train); xv009.n01/n03
  flipped the WRONG way (expected-invalid now accepted — XML 1.1
  strictness under-detection, engine-side suspect, queued).
- **idIDREF 11 + Wild 9 → net +8 + CTA 2 + xpathDefaultNS 1.**
- **Regressions triaged in-round — 4 of 8 fixed on the spot:**
  the XML Name production allows a LEADING COLON (`:foo`, `:::` —
  Name009_2120 + xml11Support d3_4_6 ×2: our name_valid? required a
  Letter start; XML 1.0 §2.3 lists ':' as a NameStartChar), and
  IDREF tokens outside IDREF's own lexical space are not
  references (id006.v01: list-of-IDREF values carrying '29'/'97'
  — non-NCName tokens must not report unresolved).
- **The 4 baselined new failures (queued, next round):** id007.v01
  (union-token classification is pattern-blind — mixed lists whose
  members carry pattern facets (A.* vs [^A].*) classify by base
  lexical only; needs facet-aware member classification), wild046.v1
  (attribute wildcard union with notQName — 'a' rejected),
  xv009.n01/n03 (XML 1.1 strictness).

**Ledger hygiene**: `Ledger.regenerate!` now accepts
`batch_dir:` — a SNAPSHOT copy of a measured dir can be ledgered
while concurrent sessions re-measure into tmp/ (the shared dir
read as 5800/6048 mid-write twice; the private-dir measure gave
6048/6048 coherent). The measure children pattern lives in
/tmp/xsd_private_measure.rb this round (the Rakefile task writes
the shared dir only).

## The train-regression round (2026-12-13): XSD whitespace, member patterns, name tables

3 wins, ZERO regressions (1.0 stable 4667/4696; 1.1: 5892 →
**5895/6048 = 97.47%**, failures 156 → 153). The four baselined
new-train failures close three ways:

- **XSD whitespace is the XML S production STRICTLY** (xv009.n01):
  ValueSpace gains XSD_WHITESPACE (`#x20 #x9 #xD #xA`) with
  xsd_collapse / xsd_split, and EVERY value tokenization site
  converts off Ruby's `\s` — which additionally admits #xB, #xC,
  #x85 and the Unicode line/paragraph separators, so lists split
  where XSD sees one token ("ABC&#xc;DEF" is ONE invalid NMTOKEN).
  Sites: the token-derived lexicals, list bases, base64/hexBinary
  whitespace stripping, the whiteSpace facet validator, list-item
  and fixed-value tokenization in the type/attribute rules, and
  the ID/IDREF token paths.
- **Union-token classification honors member PATTERNS** (id007.v01):
  the resolver's builtin_member_guards returns [leaf, patterns] in
  derivation order — patterns accumulate down a restriction chain —
  and a token belongs to the first member whose base lexical AND
  patterns accept it (a member restricting xs:IDREF with pattern
  "A.*" claims only A-prefixed tokens; "B001" belongs to the next
  member).
- **The name lexicals exclude the never-NameChars** (xv009.n03):
  NCName/Name/NMTOKEN share name_lexical? — start character, then
  NameChars none of them on NAME_EXCLUDED (×, ÷, the space/line/
  paragraph separators U+2000-200F/U+2028-202F/U+205F/U+3000, the
  BOM). The broad À-￿ range admitted U+2028 as a NameChar.
- **wild046.v1 is MODEL-GATED**: an element carrying an
  `xmlns:*` declaration on ITSELF is dropped at parse (xs:any,
  xs:attribute, xs:anyAttribute alike) — filed lutaml#1606 (the
  model repo is now lutaml/lutaml; lutaml-model redirects).

REMAINING XmlVersions (13): xv009.v02 needs the XML 1.1 Name
tables (U+2070, astral U+10000-EFFFF are XML 1.1 NameChars — our
classes are 1.0-shaped and version-blind); xv100* are the
XML-1.0-vs-1.1 document-declaration family.

## The wiring round (2026-12-13): IC `ref`, component vc:*, lax CTA admission

9 wins, ZERO regressions (1.0 stable 4667/4696; 1.1: 5895 →
**5904/6048 = 97.61%**, failures 153 → 144). Three wirings of the
mappings the 0.8.198/0.12 model delivery shipped:

- **Identity-constraint `ref`** (Id/id040/id043): the resolver
  indexes every NAMED constraint — top-level AND element-scoped
  (the suite's unique-clause lives on the sibling chap particle,
  not the schema root) — and the rule resolves a ref'd constraint
  to that definition before evaluating. Refactor hazard caught by
  rspec: the owner DECLARATION (schema-side field descents) must
  thread through the evaluation separately from the instance
  element.
- **Component-level conditional inclusion** (VC/vc011-022 +
  conditionalInclusion + IBM vc_007): the resolver gains
  schema_version (threaded RuleEngine ← ValidationJob) and
  vc_included? — a declaration whose condition fails is INERT at
  every consumption site (the index guards, the shared particle
  matcher, the attribute-rule collection). The §4.2 quantifiers:
  typeAvailable/facetAvailable require ALL named items available;
  the Unavailable forms require ANY unavailable. Availability is
  STRICT (the lenient resolution fallback must not make unknown
  types look available; a builtin PREFIX is not enough — the name
  must be in the builtin table, with xs:error the 1.1-only entry).
  xs:error's value space is EMPTY (any value violates it).
- **Lax CTA admission** (vc_007_3): an attribute declared by one of
  the element's alternative types is admitted by the Ruby rule —
  the engine (additive, authoritative for the CTA composition)
  still rejects non-selected applications. Admission only, never
  requirement.

PROBE ARTIFACT recorded: family sweeps comparing against
`Case#expected` mislabel version-split cases — compare against
`expected_for(version)` (vc001.n1 "failed" a sweep while passing
the ledger).

## The override round (2026-12-14): `xs:override` wiring, strict root, direct `xs:NOTATION`, engine discovery

20 wins, ZERO regressions (1.0 stable 4667/4696; 1.1: 5904 →
**5924/6048 = 97.95%**, failures 144 → 124 — the entire `Override/`
family clears 20 → 0):

- **Resolver `xs:override` composition** (`Override/over001-030`):
  `SchemaDefinitionResolver` indexes `Override#composed` views
  (passing the overriding schema's namespace down for chameleon
  overrides like `over019`/`over020`) and shares a `nested_documents`
  helper across type and group resolution.
- **Strict root declaration** (`over018.n02`, `over019.n02`):
  `ValidationJob#validate_root_declaration` resolves via
  `resolve_strict` so an unnamespaced root cannot anchor against a
  namespaced declaration through the unique-name fallback.
- **Direct `xs:NOTATION` rejection** (`over027.n01`): XSD 1.0 §3.2.19
  / 1.1 §3.3.19 forbid direct use of `xs:NOTATION`; attributes and
  elements typed `xs:NOTATION` directly report
  `abstract_notation_type` while derived `simpleType` restrictions
  with enumeration facets continue to validate normally.
- **Engine root discovery for `xs:override`** (`over010.n01`):
  `EngineContext.compile_schema` adds composed view top-level element
  names to `element_names` so `findings_for` runs against the
  natively-compiled override schema (leptris already evaluates
  overridden assertions — only root discovery was skipping it).

## The element-facet tails round (2026-12-14): datatypes, facets, xs:all, multi-head substitution, XML 1.1 names

32 wins, ZERO regressions (1.0 stable 4667/4696; 1.1: 5924 →
**5956/6048 = 98.48%**, failures 124 → 92):

- **Datatypes**: decimal + dateTimeStamp lexicals in `ValueSpace`
  (the timestamp timezone REQUIRED); timezone-aware UTC-instant range
  comparisons for date/gDay (the +11:00 vs +13:00 ordering; calendar
  fragments anchor on the 1972 reference year, mixed-tz facets
  abstain); precisionDecimal minScale/maxScale on the element lane
  (class-gated to RestrictionSimpleType).
- **Facets**: restriction-of-list pattern/enumeration/length apply to
  the whole collapsed list lexical (§4.3.4 — d2_4_1_2v01);
  enumerations compare the whiteSpace-normalized lexical
  (d4_3_6v01's collapse-to-empty); xsi:nil content check is now
  STRICT (whitespace text nils a nillable mixed element — all004.n02);
  an unresolvable list itemType rejects the instance (missing006.n1);
  nested-union member derivation for xsi:type (s3_16_2v07's
  unionAll→union1All→u1_string flatten).
- **xs:all (XSD 1.1)**: all-to-all extension merges both member sets
  into one all (§3.4.2.3.3 — all301/304/306); the matcher's new
  ExactAll path enforces exact per-member minOccurs..maxOccurs on
  element AND wildcard members with element-over-wildcard capacity
  spillover (§3.8.4 — all304's wildcard minimums); all314's optional
  alls carry their own minOccurs; element-only complex types reject
  non-whitespace character data (§3.4.4 — all307.n01).
- **Multi-head substitutionGroup** (XSD 1.1 §2.2.2.3): the chains
  walk EVERY head (substitutionGroup="h1 h2" — Subsgroup 001/002,
  s2_2_2v01/02); the occurrence rule abstains when a sibling
  declaration can match the same child (per-name counting cannot
  attribute).
- **XML 1.1 names**: \i/\I/\c/\C translate through the exact
  XML 1.0 5e / 1.1 NameStartChar + NameChar productions (astral
  U+10000-EFFFF included — xv006/xv008/xv009.v02); local element
  declarations honor an explicit `targetNamespace` attribute
  (constraintsOnAttribute family).
- **Identity constraints**: IC field values resolve their declared
  type on the MATCHED field node (not the selector node), and
  float/double keys treat NaN as equal to NaN (bug 9196 —
  unique003.n1); the xpathDefaultNS keyref case passes through the
  field-node fix.

## The arbitration wave (2026-12-14, same branch): engine false positives + openContent-only types

+13 wins (1.0 4667 → 4669/4696; 1.1 5956 → **5967/6048 = 98.66%**,
failures 92 → 81), zero regressions:

- **Engine strict-attribute re-checks arbitrate against a package-wide
  PROHIBITED-DECLARATION scan** (attP031, attZ015): the resolver
  indexes every `use="prohibited"` attribute (global attributes,
  attributeGroup definitions, complexType attribute lists, content
  parts); an engine "not declared (strict)" finding drops only when
  the attribute name carries a prohibited declaration somewhere — the
  suite-ignored inert-combo class. Wildcard-only and targetNamespace
  declarations stay engine-trusted (wild017/wild055/target003.
  n2/s3_2_3ii01 regressed in the first cut and pinned the gate).
- **Engine lexical rejections arbitrate against the Ruby type rule,
  ONLY for single-step pattern-only name-family restrictions**
  (XmlVersions ×8): the type must be one restriction of a
  string/token/Name-family builtin with patterns alone — named-base
  chains keep the engine verdict (stZ037's cross-step pattern
  conjunction; errF001's length chain regressed in the first cut).
  The scratch re-run must be clean on EVERY element the finding's
  element NAME matches (engine findings carry no structured
  location).
- **openContent-only complex types**: a type with no particles but an
  effective openContent wildcard validates its children against the
  wildcard instead of reporting empty-content (openContent/s3_4_1v03).
- **CTA dispatch REVERTED**: selecting the matched alternative's type
  for the content walk traded one win for 8 invalid-detection losses
  (cta0001/0040/0041, s3_12ii — the alternative's own constraints
  must reject too, which needs the full CTA machinery). Registered as
  a design item; inline alternative types + alternative vc:* remain
  model-gated (lutaml/lutaml#1620).

REMAINDER 81 (1.1): Open 19 + openContent 4 + wild074 = 24 on the
schema-level `defaultOpenContent` (model unmapped + engine gap —
lutaml/lutaml#1620 + leptris-ruby#714); assertion 7 + assert/Assert 4
+ attP031-class singletons = the OccurrenceProductGuard keeps
assertion-carrying schemas engine-inert (unbounded siblings ×
maxOccurs products; the engine itself evaluates them fine — guard
policy round); CTA 10 = moxml#622/#632 lineage + model-gated inline
alternatives; Regex 21 contested; wild046 lutaml#1606; gMonth_
pattern001 contested. REMAINDER 27 (1.0): attP031/attZ015 flip,
stE069 leptris-ruby#713 (phantom assertion), the contested tail.

## The guard-policy round (2026-12-15): per-path occurrence products, engine un-gating, claim-gated arbitration

10 wins, ZERO regressions (1.0 4667 → 4669/4696; 1.1 5967 →
**5977/6048 = 98.72%**, failures 81 → 71):

- **OccurrenceProductGuard per-path products**: the guard multiplied
  occurrence bounds across SIBLINGS — siblings live on different
  root-to-leaf paths, so their bounds never compound (only nesting
  does). The twin-unbounded schema (d4_3_15ii04) gated the engine's
  assertion evaluation; the per-path max now un-gates it while the
  crash class (particlesZ034_b's nested products) stays gated. Group
  refs without an expander degrade to the per-path product instead of
  blanket-gating (assert/assert_018).
- **Engine un-gating falses**: the newly-assessed schemas surface
  engine false content rejects on all-optional/all-container shapes
  (particlesEa004/011/018, groupO004v) and a nillable miss
  (all004.v02). Two arbitrations, both tightly gated:
  engine content findings drop only when the Ruby matcher ACCEPTED
  the element in the real walk (published claims) AND the model
  contains an xs:all AND has no wildcard AND carries no effective
  openContent — every other engine content finding stays (wildZ010's
  wildcard-strict, CTA compositions, redefine bodies, s3_4_6ii03's
  notQName are engine-only detectors); engine nillable findings drop
  when the declaration is nillable (angle-bracket element spelling).
- **xs:redefine + unbounded-wildcard schemas stay engine-gated**:
  the native `xsd_check_substitution_groups` goes pathological
  (hours inside strcmp loops) compiling schQ3_a's redefine-with-
  unbounded-##any-choice after accumulated compiles in one process —
  the shape is gate-checked per schema (both model families walked,
  ancestor bounds carried down). Plain redefines keep the engine's
  composed coverage (Open/open042's restriction detection).
- **The engine content short-circuit no longer swallows all-shape
  assessments** — an xs:all anywhere in the model (group refs
  expanded) stays Ruby-decided, publishing the accept claims the
  arbitration consumes.

REMAINDER 71 (1.1): defaultOpenContent 24 (model+engine gated),
CTA 10 (moxml#622/#632 + model-gated inline alternatives), Regex 21
contested, assertion singletons 3, Regex_w3c/others — see register.
REMAINDER 27 (1.0): the contested tail + stE069 (leptris-ruby#713).
The native compile hang is filed with leptris with the sample
evidence.

## The CTA dispatch round (2026-12-15): conditional type assignment replaces the declared type

3 wins, ZERO regressions (1.0 unchanged 4669/4696; 1.1 5977 →
**5980/6048 = 98.88%**, failures 71 → 68):

- **XSD 1.1 §3.13.3 conditional type assignment**: the FIRST
  xs:alternative whose test condition holds REPLACES the declared
  type for every assessment — the type rule (complex/simple/builtin
  checks), the content rule's effective particles, and the attribute
  surface check. The test XPath is evaluated against the instance
  element via moxml (`mox.xpath(test)`; a boolean answers directly, a
  node-set by non-emptiness); an alternative with no test is the
  fallback. Wins: assert_019_2, typeAlternatives_001_2, and
  cta0044.n01 (the selected aType_f's `use="prohibited"` `r` attribute
  is caught through the alternative's attribute surface).
- Only NAMED alternative types resolve — inline complexType/simpleType
  bodies and vc:* conditional attributes remain unmapped by the 0.12
  model (lutaml/lutaml#1620).

REMAINDER 68 (1.1): Regex_w3c 21 contested, Open 19 + openContent 4 +
defaultAttributesApply 4 (defaultOpenContent model+engine gaps —
#1620 + leptris-ruby#714), CTA 9 (moxml#622/#632 + inline
alternatives), Wild 2, constraintsOnAttribute 2, and singletons
(All/all007 #1620, Assert/assert011, TargetNS/targetNamespace ...).
REMAINDER 27 (1.0): the contested tail + stE069 (leptris-ruby#713).

## The remainder wave (2026-12-16): open content, defaultAttributes, redefine, CTA data model

46 wins, ZERO regressions (1.0 4669 → **4670/4696**, 26 failures;
1.1 5980 → **6026/6048 = 99.64%**, failures 68 → 22 — the 22 are
exactly the contested set: Regex_w3c 21 + gMonth_pattern001):

- **XSD 1.1 §3.4.2.3.3 open-content mapping (clauses 1-6)**: full
  content-type reduction — effective mixed/explicit content, explicit
  content type (restriction/extension incl. base open content),
  wildcard element (explicit openContent of the type/part, else the
  owning schema's defaultOpenContent gated on variety/appliesToEmpty),
  union of W with inherited open content, default mode interleave, and
  mode none returning the explicit content type (an extension's base
  open content survives — open031). Wildcards compile as a list in the
  matcher; rule_engine's skip-wildcard check includes effective open
  content.
- **§3.4.2.4 defaultAttributes**: the schema's defaultAttributes QName
  resolves through that schema document's xmlns bindings (unprefixed =
  default namespace) and applies to each complexType in the document
  unless defaultAttributesApply=false — default attribute uses and
  wildcard join the attribute rule.
- **§4.2.2 redefine complex-type bodies**: the redefine body is the
  effective type; a self-referencing base names the original target
  declaration (originals kept identity-keyed; resolve_base_type hook).
- **Local targetNamespace and model gaps**: explicit local element and
  attribute targetNamespace wins over form/attributeFormDefault;
  Element targetNamespace, All#group, Alternative inline
  complexType/simpleType, Schema xpathDefaultNamespace, and Attribute
  inheritable mapped via xsd_model_extensions.
- **CTA in the XSD 1.1 §3.13.3 data model** (CtaConditionEvaluator):
  synthetic attribute-only element node (own + inheritable attributes,
  the attribute USE's inheritable winning over the declaration's; no
  parent/children), static namespaces from
  schema/declaration/alternative, xpathDefaultNamespace (local/schema,
  ##targetNamespace/##defaultNamespace/URI), and the XPath 2.0 forms
  the suite uses lowered directly or onto XPath 1.0 (resolve-QName /
  xs:QName, namespace-uri-from-QName, base-uri/static-base-uri
  ends-with, default-collation, node-name, instance of
  element/attribute/integer, empty/collection/position/last, word
  operators, idiv, cast-as numeric/boolean). Builtin alternative types
  (xs:error, xs:date, ...) and inline alternative complex/simple types
  resolve; document_base_uri plumbs to XmlNavigator#base_uri; the
  engine's base-uri-blind xs:error CTA finding arbitrates against Ruby
  CTA selection (cta0021).
- **Assertion facets**: QName attribute values check their prefix is
  bound in scope (cta0006.n02); engine `assertion facet failed` phantom
  findings drop only when no assertion exists anywhere in the
  declaration's type chain (list itemType/union memberTypes/attribute
  types walked — stE069); an assertion calling an unavailable
  external-document function (doc/document/collection) fails
  (assert011).
- **All/all007**: nested xs:all group members flatten recursively for
  the exact-all matcher.

REMAINDER 22 (1.1): Regex_w3c 21 + gMonth_pattern001 contested — no
actionable failures left. REMAINDER 26 (1.0): the contested tail only
(stE069 fixed).

## The full-suite activation round (2026-12-17): all eight contributors

The remaining official contributors (nist 19,217; sun 929; wg 48;
boeing 12; oracle 17) are now measured: `VERSION_CONTRIBUTORS` covers
all eight contributors, the suite's `version` tokens select applicable
test groups for the 1.0 reading (1.1-only groups excluded), and a
cached JSON case manifest keeps sharded measure workers from re-parsing
the 34 MB NIST testSet. **1.1: 26248/26271 = 99.91% (23 failures);
1.0: 24960/24987 = 99.89% (27 failures).** Every remaining failure is
a contested reading: the 22 known disputed cases, plus
`substitution-groups/sg-abstract-upa2/e1bis.xml` (the testSet points
that test at the same `e1.xml` instance as the adjacent case with the
opposite expected validity — a suite-metadata copy bug), plus the four
documented version-split cases under 1.0.

The 94 new 1.1 failures (and the 1.0-only families) were closed with
zero regressions:

- **DTD internal entity expansion** in `XmlEncoding.decode` (recursive
  internal general entities, DOCTYPE internal subset dropped) and a
  parse-entry prepend so nested include/import documents decode too —
  the IRI type library builds its patterns from `&URI;` entities (6
  cases).
- **Engine lexical arbitration** extended to enumeration-bearing
  name-family restrictions and enabled under the 1.0 reading — the
  SType Unicode NCName enumerations (~50) and XmlVersions `\i` cases
  (8); the Ruby scratch re-run stays the gate.
- **Namespace-aware xsi:type resolution** (`XsiType`): the QName
  resolves through the instance element's in-scope namespaces (prefixed
  and default), whitespace-collapsed; undeclared-root and simple-type
  override assessment anchored; engine prefix findings arbitrated;
  unprefixed builtin references resolve through the schema document's
  default namespace (xsd021).
- **simpleContent base chains**: restriction/extension over another
  complex type's simpleContent now recurse to the underlying simple
  type/builtin (baseTD).
- **redefine composition**: group bodies/self-references (original
  target group hook), redefine group element indexing, redefine
  complex-type self-base chains (xsd003a/b, ipo4), nested all/group
  flattening; `override_blocked?` and substitution block checks walk
  every derivation hop and blockDefault on complex types; substitution
  group type inheritance; substitution-block checks handle inline member
  types (disallowedSubst, elemT*, sg-*).
- **Identity value spaces**: decimal `+0`/`-0` canonicalization, QName
  {namespace, local} keys resolved through the field node's in-scope
  namespaces, xs:time keys distinguishing timezone-aware instants from
  timezone-less values (zone206), union field dedup (IdentityTestSuite,
  IdConstrDefs); engine keyref-resolution findings arbitrated.
- **Fixed values** forbid element children (valueConstraint00701m1);
  `##definedSibling` covers every element declaration in the whole
  content model incl. substitution members (sg-definedSibling); sequence
  iteration counting abstains on ambiguous single-member repeats
  (ctZ006/ctZ009/xsd003a/024); anyAttribute skip no longer validates
  declared attributes (xsd021).
- **EngineContext** decodes UTF-16 schema files for schema-set element
  names (d4_3_15 assertions, s3_3_4v05); unparsed-entity findings
  arbitrate only for DTD-less documents (DTD documents keep the finding
  — Id/id020/id021); vc-conditional assertions arbitrate against the
  assessment version (vc001/vc024; `available_facet?` gates the
  assertion facet to 1.1).

REMAINDER 23 (1.1): 22 contested + e1bis metadata contradiction.
REMAINDER 27 (1.0): 22 contested + e1bis + 4 version-split cases.




