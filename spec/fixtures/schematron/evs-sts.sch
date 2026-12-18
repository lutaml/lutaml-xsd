<?xml version="1.0" encoding="UTF-8"?>
<!--
  Schematron rules for EVS STS XML conformance.

  The structural constraints of an EVS edition in NISO STS: the national
  publication's metadata block, the EVS originator, the linked adoption,
  the reproduction-rights permissions and identifier integrity. The Ruby
  validator (Metanorma::Evs::Sts::Validator) implements the same rule ids.

  Rules:
    evs-sts-root-element         — root shall be <standard>
    evs-sts-dtd-version          — @dtd-version shall be the NISO STS 1.2 version
    evs-sts-processing-meta      — <processing-meta> with the STS tag set choices
    evs-sts-front-meta           — exactly one metadata block in <front>
    evs-sts-originator           — <originator> is EVS
    evs-sts-std-ref-datedness    — @type on every <std-ref>
    evs-sts-unique-ids           — @id values are unique NCNames
    evs-sts-national-foreword    — the national foreword as a front <sec>
    evs-sts-adoption-link        — <std-xref type="adopts"> links the base
    evs-sts-permissions          — <permissions> on the metadata block
-->
<schema xmlns="http://purl.oclc.org/dsdl/schematron" queryBinding="xslt2">
  <title>EVS STS conformance rules</title>
  <ns prefix="xlink" uri="http://www.w3.org/1999/xlink"/>

  <pattern id="evs-sts-structural">
    <rule context="/*">
      <assert id="evs-sts-root-element" test="self::standard">
        The root element shall be &lt;standard&gt;.
      </assert>
    </rule>
    <rule context="standard">
      <assert id="evs-sts-dtd-version" test="@dtd-version = '1.2'">
        &lt;standard&gt; shall declare NISO STS 1.2 (@dtd-version = "1.2").
      </assert>
      <assert id="evs-sts-processing-meta"
              test="processing-meta[@tagset-family = 'sts'][@base-tagset = 'interchange'][@table-model = 'xhtml'][@mathml-version = '3.0'][@math-representation = 'mathml'][@terminology-model = 'tbx']">
        Every &lt;standard&gt; shall declare &lt;processing-meta&gt; with the STS tag set choices (tagset-family sts, base-tagset interchange, table-model xhtml, mathml-version 3.0, math-representation mathml, terminology-model tbx).
      </assert>
    </rule>
    <rule context="standard/front">
      <assert id="evs-sts-front-meta" test="count(nat-meta | iso-meta | std-meta) = 1">
        &lt;front&gt; shall carry exactly one metadata block (&lt;nat-meta&gt;, &lt;iso-meta&gt; or &lt;std-meta&gt;).
      </assert>
    </rule>
    <rule context="standard/front/nat-meta | standard/front/iso-meta | standard/front/std-meta">
      <assert id="evs-sts-originator" test="std-ident/originator = 'EVS'">
        The metadata block's &lt;std-ident&gt; shall name EVS as the &lt;originator&gt;.
      </assert>
      <assert id="evs-sts-permissions" test="permissions">
        The metadata block shall carry &lt;permissions&gt; (the EVS reproduction-rights statement).
      </assert>
    </rule>
  </pattern>

  <pattern id="evs-sts-identifiers">
    <rule context="std-ref">
      <assert id="evs-sts-std-ref-datedness" test="@type = 'dated' or @type = 'undated' or @type = 'informal'">
        Every &lt;std-ref&gt; shall declare datedness via @type (dated, undated or informal).
      </assert>
    </rule>
    <rule context="*/@id">
      <assert id="evs-sts-unique-ids" test="matches(., '[A-Za-z_][\w.-]*') and count(//*/@id[. = current()]) = 1">
        Every @id shall be a unique NCName.
      </assert>
    </rule>
  </pattern>

  <pattern id="evs-sts-national-adoption">
    <rule context="standard/front">
      <report id="evs-sts-national-foreword" test="not(sec)">
        An EVS edition carries the Estonian national foreword as a front &lt;sec&gt;.
      </report>
    </rule>
    <rule context="standard/front/nat-meta">
      <report id="evs-sts-adoption-link" test="not(std-xref[@type = 'adopts']/std-ref)">
        An adoption links its base through &lt;std-xref type="adopts"&gt;&lt;std-ref&gt;.
      </report>
    </rule>
  </pattern>
</schema>
