///|
fn orders(input : StringView) -> @moonflat.Report raise {
  @moonflat.project(input, parents="orders", children="lines", columns=[
    { heading: "order", source: Parent("id"), kind: Numeric, },
    { heading: "sku", source: Item("sku"), kind: Text, },
    { heading: "active", source: Item("ok"), kind: Flag, },
  ])
}

///|
test "the parent ID may arrive last and large IDs remain exact" {
  let report = orders(
    (
      #|{"orders":[
      #|  {"lines":[{"ok":true,"sku":"a,b"},{"sku":"蓝色","ok":false}],"id":9007199254740993},
      #|  {"id":5,"lines":[{"sku":"x","ok":true}]}
      #|]}
    ),
  )
  assert_eq(report.written, 3)
  assert_eq(report.problems.length(), 0)
  assert_eq(
    report.csv,
    "order,sku,active\r\n9007199254740993,\"a,b\",true\r\n9007199254740993,蓝色,false\r\n5,x,true\r\n",
  )
}

///|
test "null, missing and wrong types stay distinct and good rows survive" {
  let report = orders(
    (
      #|{"orders":[{"id":1,"lines":[{},{"sku":null},{"sku":42},{"ok":true,"sku":"ok"}]}]}
    ),
  )
  assert_eq(report.csv, "order,sku,active\r\n1,ok,true\r\n")
  assert_eq(report.problems.length(), 3)
  for i, reason in ["missing", "null", "type"] {
    assert_eq(report.problems[i].reason, reason)
    assert_eq(report.problems[i].pointer, "/orders/0/lines/\{i}/sku")
  }
}

///|
test "bad nested shapes are isolated and empty arrays contribute no rows" {
  let report = orders(
    (
      #|{"orders":[0,{},{"lines":[false]},{"lines":[]}]}
    ),
  )
  assert_eq(report.csv, "order,sku,active\r\n")
  assert_eq(report.written, 0)
  assert_eq(report.problems.length(), 3)
  assert_eq(report.problems[0].pointer, "/orders/0")
  assert_eq(report.problems[1].pointer, "/orders/1/lines")
  assert_eq(report.problems[2].pointer, "/orders/2/lines/0")
}

///|
test "pointers escape literal slashes and tildes in keys" {
  let report = @moonflat.project(
    (
      #|{"a/b":[{"~subs":[{}]}]}
    ),
    parents="a/b",
    children="~subs",
    columns=[{ heading: "x", source: Item("a~/b"), kind: Text, }],
  )
  assert_eq(report.problems[0].pointer, "/a~1b/0/~0subs/0/a~0~1b")
}

///|
test "invalid JSON, duplicate keys and a wrong root fail before export" {
  for input in ["{", "{\"orders\":[],\"orders\":[]}", "[]", "{}"] {
    let result = Some(orders(input)) catch { _ => None }
    assert_true(result is None)
  }
}

///|
test "ambiguous or empty column sets are rejected" {
  let c : @moonflat.Column = { heading: "x", source: Item("x"), kind: Text, }
  for columns in [[], [c, c], [{ ..c, heading: "", }]] {
    let result = Some(
      @moonflat.project(
        "{\"orders\":[]}",
        parents="orders",
        children="lines",
        columns~,
      ),
    ) catch {
      _ => None
    }
    assert_true(result is None)
  }
}
