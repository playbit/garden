-- expect: E023 partial:1 Link the child initializer is a copy of Item, which holds links

type Item = rec n int, next opt link Item
type Chain = rec items arr 2 Item, chosen obj Item
persist chain Chain
fn partial = { newobj chain.chosen chain.items[0] }
