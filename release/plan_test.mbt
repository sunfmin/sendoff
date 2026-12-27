///|
/// All three-tool graphs, including self-dependencies and dependencies
/// through cycles. An independent closure calculation tells us exactly
/// which tools can run, without choosing an order for the scheduler.
test "every scheduled tool follows all dependencies across all three-tool graphs" {
  let names = ["cli", "parser", "helper"]
  for mask in 0..<512 {
    let graph = FixedArray::makei(3, i => {
      FixedArray::makei(3, j => (mask & (1 << (i * 3 + j))) != 0)
    })
    let tools = names.mapi((i, name) => {
      let needs = []
      for j, needed in graph[i] {
        if needed {
          needs.push(names[j])
        }
      }
      let config = {
        ..@release.defaults,
        needs: FixedArray::from_array(needs),
      }
      { ..@release.refused(name, ""), config, }
    })
    let ordered = @release.order(".", tools).repositories
    let closure = graph.map(row => row.copy())
    for k in 0..<3 {
      for i in 0..<3 {
        for j in 0..<3 {
          closure[i][j] = closure[i][j] || (closure[i][k] && closure[k][j])
        }
      }
    }
    let earlier = []
    let seen = []
    for tool in ordered {
      let i = names.search_by(n => n == tool.repo).unwrap()
      assert_false(seen.contains(i))
      seen.push(i)
      let mut cycle = false
      for j in 0..<3 {
        if closure[i][j] && closure[j][j] {
          cycle = true
        }
      }
      assert_eq(tool.reason != "", cycle)
      if !cycle {
        for j in 0..<3 {
          if graph[i][j] {
            assert_true(earlier.contains(j))
          }
        }
        earlier.push(i)
      }
    }
    assert_eq(seen.length(), 3)
  }
}
