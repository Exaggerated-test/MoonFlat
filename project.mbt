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
  let root = @json.parse(
    input,
    reject_duplicate_keys=true,
    preserve_number_repr=true,
  )
  guard root is Object(obj) else { fail("Expected a root object") }
  guard obj.get(parents) is Some(Array(groups)) else {
    fail("Expected an array in root field '\{parents}'")
  }
  let out = StringBuilder()
  write_record(out, columns.map(c => c.heading))
  let problems : Array[Problem] = []
  let mut written = 0
  for i, group in groups {
    let base = "/\{pointer_key(parents)}/\{i}"
    guard group is Object(parent) else {
      problems.push({ pointer: base, reason: "expected object", })
      continue
    }
    let items_path = base + "/" + pointer_key(children)
    guard parent.get(children) is Some(Array(items)) else {
      problems.push({ pointer: items_path, reason: "expected array", })
      continue
    }
    for j, item in items {
      let path = "\{items_path}/\{j}"
      guard item is Object(record) else {
        problems.push({ pointer: path, reason: "expected object", })
        continue
      }
      let cells = []
      for column in columns {
        let (source, prefix, key) = match column.source {
          Parent(key) => (parent, base, key)
          Item(key) => (record, path, key)
        }
        match scalar(source.get(key), column.kind) {
          Ok(field) => cells.push(field)
          Err(reason) => {
            problems.push({ pointer: prefix + "/" + pointer_key(key), reason, })
            break
          }
        }
      }
      if cells.length() == columns.length() {
        write_record(out, cells)
        written += 1
      }
    }
  }
  { csv: out.to_string(), written, problems, }
}
