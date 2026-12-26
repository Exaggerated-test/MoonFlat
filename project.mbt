///|
/// A column pulls one scalar from the item or the object containing its array.
pub(all) enum Source {
  Parent(String)
  Item(String)
}

///|
/// The conversion never coerces strings into numbers or booleans.
pub(all) enum Kind {
  Text
  Numeric
  Flag
}

///|
/// The position in the list determines the position in the CSV.
pub(all) struct Column {
  heading : String
  source : Source
  kind : Kind
}

///|
/// Locations are zero-based JSON Pointers. A missing field points to the
///  position it would have occupied.
#derive(Eq)
pub struct Problem {
  pointer : String
  reason : String
}

///|
/// Each invalid row contributes one problem for its first invalid field.
pub struct Report {
  csv : String
  written : Int32
  problems : Array[Problem]
}

///|
fn pointer_key(key : String) -> String {
  key.replace_all(old="~", new="~0").replace_all(old="/", new="~1")
}

///|
fn scalar(value : Json?, kind : Kind) -> Result[String, String] {
  match (value, kind) {
    (None, _) => Err("missing")
    (Some(Null), _) => Err("null")
    (Some(String(s)), Text) => Ok(s)
    (Some(Number(_, repr=Some(token))), Numeric) => Ok(token)
    (Some(Number(n, repr=None)), Numeric) => Ok(Json::number(n).stringify())
    (Some(True), Flag) => Ok("true")
    (Some(False), Flag) => Ok("false")
    _ => Err("type")
  }
}

///|
/// Project a root object's array and one level of child arrays.
///  Invalid configuration or invalid JSON fails the whole operation.
///  Recoverable record errors are collected in the returned report.
pub fn project(
  input : StringView,
  parents~ : String,
  children~ : String,
  columns~ : Array[Column],
) -> Report raise {
  guard !columns.is_empty() else { fail("At least one column is required") }
  let headings : Map[String, Bool] = Map([])
  for column in columns {
    guard !column.heading.is_empty() && !headings.contains(column.heading) else {
      fail("Column headings must be unique and non-empty")
    }
    headings[column.heading] = true
  }
  // Keep literal field names in this convenience API (including dots).
  // Both APIs share traversal, type validation and CSV encoding.
  let mapping : Mapping = {
    prefix: [parents],
    steps: [[children]],
    max_depth: 256,
    max_record_units: input.length(),
    columns: columns.map(c => {
      let (from_parent, key) = match c.source {
        Parent(key) => (true, key)
        Item(key) => (false, key)
      }
      MappedColumn::{
        name: c.heading,
        from_parent,
        keys: [key],
        kind: Some(c.kind),
      }
    }),
  }
  let out = StringBuilder()
  let problems : Array[Problem] = []
  let mut written = -1 // The first callback writes the CSV header.
  let stream = Stream::start(
    mapping,
    row => {
      out.write_string(row)
      written += 1
    },
    (pointer, reason) => problems.push({ pointer, reason, }),
  )
  stream.feed(input)
  stream.finish()
  { csv: out.to_string(), written, problems, }
}
