///|
let demo =
  #|{"orders":[
  #|  {"items":[{"sku":"A,1","qty":2},{"sku":"B","qty":null}],"id":"ORD-7"},
  #|  {"id":"ORD-8","items":[{"sku":"C","qty":1}]}
  #|]}

///|
fn main {
  let input = match @env.args() {
    [_] => demo
    [_, "--json", document] => document
    _ => {
      println("Usage: moon run cmd/main [-- --json '<document>']")
      @env.exit(2)
    }
  }
  let report = @flat.project(input, parents="orders", children="items", columns=[
    { heading: "order_id", source: Parent("id"), kind: Text, },
    { heading: "sku", source: Item("sku"), kind: Text, },
    { heading: "quantity", source: Item("qty"), kind: Numeric, },
  ]) catch {
    err => {
      println("Invalid input: \{err}")
      @env.exit(2)
    }
  }
  println(report.csv)
  println("Rows written: \{report.written}")
  for problem in report.problems {
    println("\{problem.pointer}: \{problem.reason}")
  }
}
