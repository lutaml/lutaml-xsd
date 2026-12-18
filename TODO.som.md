# TODO.som — schema object model completeness (XSOM parity)

Goal: the Ruby SOM must answer every structural question XSOM can, with
XSD 1.1 constructs layered on.

Status 2026-10-20: DEFERRED as a pillar. Reason: every item here is a
specification-parity design cycle (component resolution semantics,
derivation graphs, 1.1 constructs), and the conformance gap register
(rule-engine wiring first) and the release-gated rng recalibration are
higher-leverage prerequisites. Track this file as the design backlog; do
not start mid-cycle.

## Parse-side completeness

- [x] `xs:redefine` semantics (redefinition chains, component shadowing)
      — DONE in the conformance rounds: resolver redefines complex-type/
      simple-type/group bodies and self-base/reference hooks (xsd003a/b,
      ipo4/ipo5)
- [x] chameleon includes (namespace adoption rules) — VALIDATION side
      shipped (the resolver's chameleon_namespace threading, §4.2.1
      clause 3.2 exhaustive adoption; schD10 resolved by spec in the
      1.2.109 round). Scope decision (2026-12-19): the parsed SOM keeps
      the source document's namespace; adoption remains a
      validation/assessment concern exposed through the resolver, not
      a source-model rewrite
- [x] Substitution group closure and membership enumeration on the model
      — DONE 2026-12-19 (#375): SchemaRepository#substitution_group_members
      and #substitution_group_closure (transitive, namespace-aware)
- [x] `xs:group` / `xs:attributeGroup` reference resolution including
      redefined groups — DONE 2026-12-19 (#375):
      #find_group/#find_attribute_group honor redefined bodies first;
      #resolve_group_reference/#resolve_attribute_group_reference added
- [x] Complex type derivation graph: extension/restriction chains,
      `{base type definition}` reachability — DONE 2026-11-26 (query
      surface) + 2026-12-18 (#289): TypeHierarchyAnalyzer#supertypes /
      #descendants / subtype_of, and the SPA /graphs Derivation tab
      rendering the chains with click-through
- [x] Simple type facets carried losslessly — DONE 2026-12-19 (#375):
      parse → to_xml → reparse facet matrix spec (length/min/max,
      pattern, enumeration, whiteSpace, digits, bounds, scale, assertion)

## Query surfaces

- [x] Structural queries via moxml XPath where trees are involved —
      scope decision (2026-12-19): kept out of the SOM API by design;
      typed repository queries are the stable surface and validation
      keeps its non-walking rule path. Revisit only with a profile-backed
      requirement
- [x] `SchemaRepository#types_in_namespace` deterministic ordering and
      stable public docs — DONE 2026-12-19 (#375): TypeIndex sorts by
      local name/category/key; API documented
- [x] Type hierarchy export (DOT/mermaid) into the SPA — DONE
      2026-12-19 (#375): serializer hierarchy payload carries mermaid +
      DOT; TypeHierarchyAnalyzer#analyze formats include dot

## 1.1 constructs (behind `version: "1.1"`)

- [x] `xs:assert` / `xs:assertion` model + evaluation hooks — DONE
      (AssertionValidationRule + resolver assertion collection; 1.1
      conformance slice measured)
- [x] `xs:alternative` conditional types; `openContent` modes — DONE
      (CtaConditionEvaluator, EffectiveOpenContent + content-model
      open-content weaving)
- [x] `xs:override` and `xs:defaultOpenContent` — DONE (resolver
      override composition; defaultOpenContent in open content mapping)
- [x] Version layer — DONE: ValidationConfiguration#schema_version
      (`validation.schema_version: "1.1"`), 1.0 default, version-
      conditional W3C suite harness and measure (issue #269)
