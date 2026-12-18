# TODO.interop — bridges: RNG, JSON Schema, LutaML cross-model

Goal: no schema format is an island; every bridge lands in the LutaML
model-driven documentation pipeline.

Status 2026-10-20: RNG bridge migrated to Moxml; JSON Schema exporter
delivered; remaining items deferred with reasons below.

## RelaxNG bridge (rng gem, ~/src/lutaml/rng — its own repo + PR flow)

- [x] Migrate rng gem to Moxml (rng PR #35): five Nokogiri files ported
      (rnc_to_rng_converter, rnc_parser, test_suite_parser,
      schema_validator, external_ref_resolver); `nokogiri` removed from
      the runtime dependencies, `moxml` added; dev Gemfile runs leptris
- [x] Round-trip coverage: the rng suite's RNC ↔ RNG round-trip and
      spec-test suites pass on the Moxml converter (1056 examples; two
      environmental timing guards were widened to pathological-regression
      budgets — they also failed on pre-migration main on loaded machines)
- [x] rng 0.3.9 baseline recalibration (2026-10-21): converter expectations
      re-baselined against the fixed include processor — complex types
      170, simple types 13, elements 203, groups 237, attribute_groups
      44; sections sequence: 7 choices / 1 group / 1 element (`sections`
      present via bsi's override, trace in rng PR #34)
- [x] `rng ~> 0.3.9` pinned in lutaml-xsd (2026-10-21)

## JSON Schema bridge

- [x] XSD → JSON Schema (draft 2020-12) exporter:
      `Lutaml::Xsd::JsonSchemaExporter` — objects from complexTypes,
      properties/required from sequences and attributes, arrays from
      repeated particles, enum/pattern/length/range facets, builtin type
      mapping, `const` for fixed values, nillable → null union
- [x] Loss table documented in docs/JSON_SCHEMA.adoc (XSD regex dialect,
      identity constraints, substitution groups, derivation flattening,
      wildcards, defaults, mixed content, XSD 1.1)
- [x] SPA "export JSON Schema" action per package — DONE 2026-11-14
      (PR #278): `GET /api/json-schema` in `lutaml-xsd serve` + the
      playground "Export JSON Schema" button; the golden contract
      pinned (issue #133 closed)

## LutaML cross-model (the differentiator)

- [x] XSD → LutaML model export — DONE 2026-12-18 (#290):
      docs/MODEL_EXPORT.adoc (target representation = Ruby
      Lutaml::Model::Serializable class skeletons + loss table),
      Lutaml::Xsd::ModelExporter (one file per target namespace,
      complexType/element classes, inline complex types, enumerations
      as values:, flattening of derivation/groups), CLI
      `lutaml-xsd model PACKAGE.lxr --output DIR`, and the golden spec
      spec/fixtures/model_export_golden/test.rb
- [ ] Metanorma integration for schema-package documentation —
      DEFERRED → FILED as issue #291 (the unitsml corpus is the
      concrete target: its schema-document sections are hand-maintained
      today)

## Adjacent (evaluate, don't commit)

- [x] ISO Schematron rule-engine plugin — DONE 2026-12-18 (#292):
      survey found real rulesets in the metanorma-family STS corpora
      (metanorma-iso/sts-specs iso-sts.sch, metanorma-evs, metanorma-oiml)
      and ISO TC 211/TC 184/OGC-GML corpora; implemented
      SchematronRuleset + SchematronEvaluator + document-scoped
      Rules::SchematronRule, config/CLI (--schematron), tests and
      docs/SCHEMATRON.adoc (plugin boundary + XPath adapter profile)
