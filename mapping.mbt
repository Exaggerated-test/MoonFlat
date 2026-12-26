///|
/// Each array step holds the object keys up to its [*]. The stream reader
/// consumes the prefix and passes one element at a time to emit.
priv struct Mapping {
  prefix : Array[String]
  steps : Array[Array[String]]
  columns : Array[MappedColumn]
  max_record_units : Int32
  max_depth : Int32
}

///|
priv struct MappedColumn {
  name : String
  from_parent : Bool
  keys : Array[String]
  kind : Kind?
}

///|
fn check_mapping_keys(
  obj : Map[String, Json],
  allowed : Array[String],
  context : String,
) -> Unit raise {
  for key in obj.keys() {
    guard allowed.contains(key) else {
      fail("Unknown \{context} option '\{key}'")
    }
  }
}

///|
fn mapping_limit(
  obj : Map[String, Json],
  key : String,
  fallback : Int32,
  maximum : Int32,
) -> Int32 raise {
  match obj.get(key) {
    None => fallback
    Some(Number(n, repr=Some(token))) if n >= 1.0 &&
      n <= maximum.to_double() &&
      !token.contains_any(chars=".eE") => n.to_int()
    _ => fail("\{key} must be an integer from 1 to \{maximum}")
  }
}

///|
fn mapping_key(key : StringView, path : String) -> String raise {
  guard !key.is_blank() && !key.contains_any(chars="[]*") else {
    fail("Invalid key in path '\{path}'")
  }
  key.to_owned()
}

///|
fn array_steps(path : String) -> Array[Array[String]] raise {
  let steps = []
  let mut keys = []
  for part in path.split(".") {
    if part.strip_suffix("[*]") is Some(key) {
      if !(key.is_empty() && steps.is_empty() && keys.is_empty()) {
        keys.push(mapping_key(key, path))
      }
      steps.push(keys)
      keys = []
    } else {
      keys.push(mapping_key(part, path))
    }
  }
  guard !steps.is_empty() && keys.is_empty() else {
    fail("records must end with [*]")
  }
  steps
}

///|
fn mapped_column(value : Json, index : Int32) -> MappedColumn raise {
  let label = "columns[\{index}]"
  guard value is Object(obj) else { fail("\{label} must be an object") }
  check_mapping_keys(obj, ["name", "source", "type"], label)
  guard obj.get("name") is Some(String(name)) && !name.is_blank() else {
    fail("\{label}.name must be a non-empty string")
  }
  guard obj.get("source") is Some(String(source)) &&
    source.split_once(".") is Some((scope, path)) &&
    (scope == "item" || scope == "parent") else {
    fail("\{label}.source must start with parent. or item.")
  }
  let keys = []
  for key in path.split(".") {
    keys.push(mapping_key(key, source))
  }
  let kind = match obj.get("type") {
    None => None
    Some(String("string")) => Some(Kind::Text)
    Some(String("number")) => Some(Kind::Numeric)
    Some(String("boolean")) => Some(Kind::Flag)
    _ => fail("\{label}.type must be string, number or boolean")
  }
  { name, from_parent: scope == "parent", keys, kind, }
}

///|
fn parse_mapping(config : StringView) -> Mapping raise {
  let value = @json.parse(
    config,
    reject_duplicate_keys=true,
    preserve_number_repr=true,
  )
  guard value is Object(obj) else { fail("Mapping must be an object") }
  check_mapping_keys(
    obj,
    ["records", "columns", "max_record_units", "max_depth"],
    "mapping",
  )
  guard obj.get("records") is Some(String(path)) else {
    fail("records must be a path string")
  }
  let steps = array_steps(path)
  let prefix = steps.remove(0)
  guard obj.get("columns") is Some(Array(values)) && !values.is_empty() else {
    fail("columns must be a non-empty array")
  }
  let names : Map[String, Bool] = Map([])
  let columns = []
  for i, value in values {
    let column = mapped_column(value, i)
    guard !names.contains(column.name) else {
      fail("Duplicate column name '\{column.name}'")
    }
    names[column.name] = true
    columns.push(column)
  }
  {
    prefix,
    steps,
    columns,
    max_record_units: mapping_limit(obj, "max_record_units", 4194304, 67108864),
    max_depth: mapping_limit(obj, "max_depth", 128, 256),
  }
}

///|
fn Mapping::header(self : Mapping) -> String {
  let out = StringBuilder()
  write_record(out, self.columns.map(c => c.name))
  out.to_string()
}

///|
/// Return the number of keys to report on failure. Successful scalar
/// lookups do not allocate a JSON Pointer for every cell.
fn mapping_lookup(
  value : Json,
  keys : Array[String],
) -> Result[Json, (Int32, String)] {
  let mut current = value
  for i, key in keys {
    guard current is Object(obj) else {
      return Err((i, if current is Null { "null" } else { "type" }))
    }
    guard obj.get(key) is Some(child) else { return Err((i + 1, "missing")) }
    current = child
  }
  Ok(current)
}

///|
fn mapping_pointer(
  base : String,
  keys : Array[String],
  count : Int32,
) -> String {
  let out = StringBuilder()
  out.write_string(base)
  for i in 0..<count {
    out.write_char('/')
    out.write_string(pointer_key(keys[i]))
  }
  out.to_string()
}

///|
fn Mapping::emit(
  self : Mapping,
  record : Json,
  pointer : String,
  csv : (String) -> Unit,
  problem : (String, String) -> Unit,
) -> Unit {
  fn visit(item : Json, path : String, step : Int32) -> Unit {
    guard item is Object(_) else { return problem(path, "expected object") }
    if step < self.steps.length() {
      let keys = self.steps[step]
      match mapping_lookup(item, keys) {
        Ok(Array(children)) => {
          let base = mapping_pointer(path, keys, keys.length())
          for i, child in children {
            visit(child, "\{base}/\{i}", step + 1)
          }
        }
        Ok(_) =>
          problem(mapping_pointer(path, keys, keys.length()), "expected array")
        Err((count, reason)) => {
          let expected = if count == keys.length() && reason == "missing" {
            "expected array"
          } else {
            "expected object"
          }
          problem(mapping_pointer(path, keys, count), expected)
        }
      }
      return
    }
    let cells = []
    for column in self.columns {
      let (source, base) = if column.from_parent {
        (record, pointer)
      } else {
        (item, path)
      }
      match mapping_lookup(source, column.keys) {
        Err((count, reason)) =>
          return problem(mapping_pointer(base, column.keys, count), reason)
        Ok(value) => {
          let kind = match (column.kind, value) {
            (Some(kind), _) => kind
            (None, Number(_)) => Numeric
            (None, True | False) => Flag
            _ => Text
          }
          match scalar(Some(value), kind) {
            Ok(cell) => cells.push(cell)
            Err(reason) =>
              return problem(
                mapping_pointer(base, column.keys, column.keys.length()),
                reason,
              )
          }
        }
      }
    }
    let out = StringBuilder()
    write_record(out, cells)
    csv(out.to_string())
  }
  visit(record, pointer, 0)
}
