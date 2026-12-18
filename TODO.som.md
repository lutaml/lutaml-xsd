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
- [~] Chameleon includes (namespace adoption rules) — the
      VALIDATION side shipped (the resolver's chameleon_namespace
      threading, §4.2.1 clause 3.2 exhaustive adoption; schD10
      resolved by spec in the 1.2.109 round); the MODEL-side
      design (namespace adoption as SOM object semantics) remains
      deferred
- [ ] Substitution group closure and membership enumeration on the model
      — DEFERRED: pairs with the conformance substitution-group gap
- [ ] `xs:group` / `xs:attributeGroup` reference resolution including
      redefined groups — DEFERRED (same design cycle)
- [x] Complex type derivation graph: extension/restriction chains,
      `{base type definition}` reachability — DONE 2026-11-26 (query
      surface) + 2026-12-18 (#289): TypeHierarchyAnalyzer#supertypes /
      #descendants / subtype_of, and the SPA /graphs Derivation tab
      rendering the chains with click-through
- [ ] Simple type facets carried losslessly — DEFERRED: covered
      opportunistically by the JSON Schema exporter tests; a dedicated
      round-trip matrix should come with the recalibration

## Query surfaces

- [ ] Structural queries via moxml XPath where trees are involved —
      DEFERRED: profile first (EngineContext already avoids Ruby walks)
- [ ] `SchemaRepository#types_in_namespace` deterministic ordering and
      stable public docs — DEFERRED: small, take it with the next
      repository-touching PR
- [ ] Type hierarchy export (DOT/mermaid) into the SPA — DEFERRED: needs
      the SPA work in TODO.docs-spa.md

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
