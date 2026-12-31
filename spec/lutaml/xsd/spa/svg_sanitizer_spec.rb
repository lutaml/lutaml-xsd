# frozen_string_literal: true

require "spec_helper"
require "lutaml/xsd/spa/svg_sanitizer"

RSpec.describe Lutaml::Xsd::Spa::SvgSanitizer do
  it "strips scripts, handlers, javascript URLs and foreign content" do
    svg = <<~SVG
      <?xml version="1.0"?>
      <!DOCTYPE svg PUBLIC "x" "y">
      <svg xmlns="http://www.w3.org/2000/svg"
           xmlns:xlink="http://www.w3.org/1999/xlink" onload="alert(1)">
        <title>Bad</title>
        <script>alert('x')</script>
        <foreignObject><div xmlns="http://www.w3.org/1999/xhtml">x</div></foreignObject>
        <a xlink:href="javascript:alert(2)"><text>link</text></a>
        <text onclick="alert(3)">ok</text>
      </svg>
    SVG
    sanitized = described_class.sanitize(svg)

    expect(sanitized).not_to include("<script")
    expect(sanitized).not_to include("onload")
    expect(sanitized).not_to include("onclick")
    expect(sanitized).not_to include("javascript:")
    expect(sanitized).not_to include("foreignObject")
    expect(sanitized).to include("<text>link</text>")
    expect(sanitized).to include("<text>ok</text>")
  end

  it "leaves ordinary diagram markup intact" do
    svg = '<svg xmlns="http://www.w3.org/2000/svg"><text>Name</text></svg>'
    expect(described_class.sanitize(svg)).to eq(svg)
  end

  it "keeps namespaced xlink references that are not script URLs" do
    svg = '<svg xmlns="http://www.w3.org/2000/svg" ' \
          'xmlns:xlink="http://www.w3.org/1999/xlink">' \
          '<use xlink:href="#node"/></svg>'
    sanitized = described_class.sanitize(svg)

    expect(sanitized).to include('xmlns:xlink="http://www.w3.org/1999/xlink"')
    expect(sanitized).to include('xlink:href="#node"')
  end

  it "fails closed on markup that cannot be parsed" do
    svg = '<svg xmlns="http://www.w3.org/2000/svg"><text>ok</svg>'
    expect(described_class.sanitize(svg)).to eq("")
  end
end
