///|
fn csv_field(text : String) -> String {
  if text.contains_any(chars=",\"\r\n") {
    "\"" + text.replace_all(old="\"", new="\"\"") + "\""
  } else {
    text
  }
}

///|
fn write_record(out : StringBuilder, cells : Array[String]) -> Unit {
  for i, cell in cells {
    if i > 0 {
      out.write_char(',')
    }
    out.write_string(csv_field(cell))
  }
  out.write_string("\r\n")
}
