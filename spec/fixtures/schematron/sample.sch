<?xml version="1.0" encoding="UTF-8"?>
<schema xmlns="http://purl.oclc.org/dsdl/schematron" queryBinding="xslt2">
  <title>Sample STS conformance rules</title>
  <ns prefix="xlink" uri="http://www.w3.org/1999/xlink"/>

  <pattern id="structural">
    <rule context="/*">
      <assert id="root-element" test="self::standard or self::adoption">
        The root element shall be standard or adoption.
      </assert>
    </rule>
  </pattern>

  <pattern id="standard-rules">
    <rule context="standard">
      <assert id="dtd-version" test="@dtd-version = '1.2'">
        The standard shall declare NISO STS 1.2.
      </assert>
      <assert id="processing-meta"
              test="processing-meta[@tagset-family = 'sts']">
        Every standard shall declare processing-meta.
      </assert>
    </rule>
  </pattern>

  <pattern id="identifier-rules">
    <rule context="*/@id">
      <assert id="unique-id"
              test="matches(., '[A-Za-z_][\w.-]*') and count(//*/@id[. = current()]) = 1">
        Every id shall be a unique NCName.
      </assert>
    </rule>
  </pattern>

  <pattern id="advisory">
    <rule context="standard/front">
      <report id="national-foreword" test="not(sec)">
        A front element should carry a section.
      </report>
    </rule>
  </pattern>
</schema>
