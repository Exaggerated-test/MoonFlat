///|
/// A single document conversion. Call feed zero or more times, then finish.
/// The callbacks run synchronously. Their output is provisional until finish
/// succeeds, so a file consumer should stage both outputs before publishing.
struct Stream {
  framer : Framer
  mapping : Mapping
  base : String
  csv : (String) -> Unit
  problem : (String, String) -> Unit
  mut open : Bool
}

///|
/// Validate a mapping and send the CSV header to the row sink.
pub fn Stream::create(
  config : StringView,
  csv~ : (String) -> Unit,
  problem~ : (String, String) -> Unit,
) -> Stream raise {
  Stream::start(parse_mapping(config), csv, problem)
}

///|
fn Stream::start(
  mapping : Mapping,
  csv : (String) -> Unit,
  problem : (String, String) -> Unit,
) -> Stream {
  csv(mapping.header())
  {
    framer: Framer::new(
      mapping.prefix,
      mapping.max_record_units,
      mapping.max_depth,
    ),
    mapping,
    base: mapping_pointer("", mapping.prefix, mapping.prefix.length()),
    csv,
    problem,
    open: true,
  }
}

///|
/// Accept a chunk of decoded Unicode text. A complete first-level record
/// can produce rows before the next chunk arrives. Errors close the stream.
pub fn Stream::feed(self : Stream, chunk : StringView) -> Unit raise {
  guard self.open else { fail("conversion closed or busy") }
  self.open = false
  self.framer.feed(chunk, (value, index) => {
    self.mapping.emit(value, "\{self.base}/\{index}", self.csv, self.problem)
  })
  self.open = true
}

///|
/// Reject truncated input and missing paths, then seal this stream.
pub fn Stream::finish(self : Stream) -> Unit raise {
  guard self.open else { fail("conversion closed or busy") }
  self.open = false
  self.framer.finish()
}
