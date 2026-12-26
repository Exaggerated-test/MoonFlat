///|
fn mapped_rows(
  mapping : Mapping,
  input : StringView,
  pointer : String,
) -> (Array[String], Array[String]) raise {
  let rows = []
  let errors = []
  mapping.emit(
    @json.parse(input, preserve_number_repr=true),
    pointer,
    row => rows.push(row),
    (path, reason) => errors.push("\{path}: \{reason}"),
  )
  (rows, errors)
}

///|
test "first array is streamed, deeper arrays expand with the first parent" {
  let mapping = parse_mapping(
    (
      #|{"records":"data.orders[*].lines[*].detail.items[*]","columns":[
      #|  {"name":"order,id","source":"parent.info.id","type":"string"},
      #|  {"name":"qty","source":"item.n.qty","type":"number"},
      #|  {"name":"ok","source":"item.ok","type":"boolean"}]}
    ),
  )
  assert_eq(mapping.prefix, ["data", "orders"])
  assert_eq(mapping.max_record_units, 4194304)
  assert_eq(mapping.max_depth, 128)
  assert_eq(mapping.header(), "\"order,id\",qty,ok\r\n")
  let (rows, errors) = mapped_rows(
    mapping,
    (
      #|{"lines":[
      #|  {"detail":{"items":[{"n":{"qty":9007199254740993},"ok":false}]}},
      #|  {"detail":{"items":[]}},
      #|  {"detail":{"items":[{"n":{"qty":1.20e3},"ok":true}]}}
      #|],"info":{"id":"甲,1"}}
    ),
    "/data/orders/2",
  )
  assert_eq(rows, [
    "\"甲,1\",9007199254740993,false\r\n", "\"甲,1\",1.20e3,true\r\n",
  ])
  assert_eq(errors, [])
}

///|
test "one wildcard makes parent and item the same object, type is optional" {
  let mapping = parse_mapping(
    (
      #|{"records":"[*]","max_record_units":67108864,"max_depth":256,
      #| "columns":[{"name":"s","source":"parent.s"},{"name":"n","source":"item.n"},
      #|            {"name":"b","source":"item.b"}]}
    ),
  )
  assert_eq(mapping.prefix, [])
  assert_eq(mapping.max_record_units, 67108864)
  assert_eq(mapping.max_depth, 256)
  let (rows, errors) = mapped_rows(
    mapping,
    (
      #|{"s":"foo\nbar","n":-0,"b":true}
    ),
    "/1",
  )
  assert_eq(rows, ["\"foo\nbar\",-0,true\r\n"])
  assert_eq(errors, [])
  let (_, invalid) = mapped_rows(mapping, "{\"s\":[]}", "/2")
  assert_eq(invalid, ["/2/s: type"])
}

///|
test "field problems stop at the first failing key per row and escape pointers" {
  let mapping = parse_mapping(
    (
      #|{"records":"orders[*].l/~[*]","columns":[
      #|  {"name":"v","source":"item.n.a~/b","type":"number"},
      #|  {"name":"p","source":"parent.id"}]}
    ),
  )
  let (rows, errors) = mapped_rows(
    mapping,
    (
      #|{"id":"ok","l/~":[{},{"n":null},{"n":42},{"n":{}},{"n":{"a~/b":null}},
      #|                   {"n":{"a~/b":"2"}},{"n":{"a~/b":2}}]}
    ),
    "/orders/0",
  )
  assert_eq(rows, ["2,ok\r\n"])
  assert_eq(errors, [
    "/orders/0/l~1~0/0/n: missing", "/orders/0/l~1~0/1/n: null", "/orders/0/l~1~0/2/n: type",
    "/orders/0/l~1~0/3/n/a~0~1b: missing", "/orders/0/l~1~0/4/n/a~0~1b: null", "/orders/0/l~1~0/5/n/a~0~1b: type",
  ])
  let (_, parent_error) = mapped_rows(
    mapping,
    (
      #|{"l/~":[{"n":{"a~/b":2}}]}
    ),
    "/orders/1",
  )
  assert_eq(parent_error, ["/orders/1/id: missing"])
}

///|
test "malformed array branches leave good siblings intact" {
  let mapping = parse_mapping(
    (
      #|{"records":"[*].groups[*].detail.items[*]","columns":[{"name":"x","source":"item.x"}]}
    ),
  )
  let (rows, errors) = mapped_rows(
    mapping,
    (
      #|{"groups":[null,{},{"detail":{}},{"detail":{"items":false}},
      #|           {"detail":{"items":[0,{"x":true}]}}]}
    ),
    "/0",
  )
  assert_eq(rows, ["true\r\n"])
  assert_eq(errors, [
    "/0/groups/0: expected object", "/0/groups/1/detail: expected object", "/0/groups/2/detail/items: expected array",
    "/0/groups/3/detail/items: expected array", "/0/groups/4/detail/items/0: expected object",
  ])
}

///|
fn reject_mapping(config : String) -> Unit raise {
  let accepted = Some(parse_mapping(config)) catch { _ => None }
  guard accepted is None else { fail("Unexpectedly accepted \{config}") }
}

///|
test "configuration rejects duplicate keys, unsupported settings and invalid limits" {
  let fields = "\"records\":\"orders[*]\",\"columns\":[{\"name\":\"x\",\"source\":\"item.x\"}]"
  for
    option in [
      "\"unknown\":true", "\"records\":\"[*]\"", "\"max_depth\":0", "\"max_depth\":257",
      "\"max_depth\":1.5", "\"max_depth\":null", "\"max_record_units\":-1", "\"max_record_units\":67108865",
      "\"max_record_units\":\"1\"", "\"max_record_units\":true",
    ] {
    reject_mapping("{\{fields},\{option}}")
  }
  let mapping = parse_mapping(
    "{\{fields},\"max_depth\":1,\"max_record_units\":1}",
  )
  assert_eq(mapping.prefix, ["orders"])
  assert_eq(mapping.max_depth, 1)
  assert_eq(mapping.max_record_units, 1)
}

///|
test "configuration rejects ambiguous paths and column definitions" {
  for
    path in [
      "", "orders", ".orders[*]", "a..b[*]", "orders[*].", "orders[*].x", "orders[0]",
      "a.[*]", "orders[*][*]", "a[*].[*]", "a.*[*]",
    ] {
    reject_mapping(
      (
        $|{"records":"\{path}","columns":[{"name":"x","source":"item.x"}]}
      ),
    )
  }
  for
    source in [
      "", "item", "item.", "parent..id", "item.id.", "x.id", "item.x[*]",
    ] {
    reject_mapping(
      "{\"records\":\"[*]\",\"columns\":[{\"name\":\"x\",\"source\":\"\{source}\"}]}",
    )
  }
  for
    columns in [
      "[]", "[false]", "[{}]", "[{\"name\":\" \",\"source\":\"item.x\"}]", "[{\"name\":\"a\",\"source\":\"item.x\",\"type\":\"text\"}]",
      "[{\"name\":\"a\",\"source\":\"item.x\",\"default\":1}]", "[{\"name\":\"a\",\"name\":\"b\",\"source\":\"item.x\"}]",
      "[{\"name\":\"a\",\"source\":\"item.x\"},{\"name\":\"a\",\"source\":\"item.y\"}]",
    ] {
    reject_mapping("{\"records\":\"[*]\",\"columns\":\{columns}}")
  }
}
