# Refactor assumptions

Where the Graph.cash docs were silent, we made the following choices.
Adjust the `queryFields` getters if the live server rejects any projection.

## Confirmed by docs
- `Profile.name` -> `SetName { name }`; `Profile.profile` -> `SetProfile { text }`;
  `Profile.pic` -> `SetPic { pic }`.
- `Post.tx_hash`, `Post.address`, `Post.text`, `Post.tx { seen }`,
  `Post.lock { profile { name { name } } }`, `Post.likes { address tip }`,
  `Post.parent`, `Post.replies`, `Post.room { name }`.
- `Tx.hash raw inputs outputs blocks seen version locktime`;
  `TxOutput { amount lock { address } }`.
- `Block.hash height timestamp`.
- `Lock.address profile txs(...)`.
- `Room.name posts(start) followers(start)`.
- `posts_newest(start: Date, tx: Hash, limit: Uint32)`.
- `graphql-transport-ws` sub-protocol, 60 s idle close, ping/pong.

## Assumed (verify against live server)
- `TxBlock` fields = `hash height timestamp`. If the server rejects the
  `Tx.blocks` projection, narrow `GraphTxBlock.queryFields` to `hash`.
- `Follow` and `RoomFollow` shapes are not documented; we do NOT project
  them in any query.
- `Block.txs` shape is not documented; we do NOT project `txs` on `Block`.
- `posts_newest` `start` is serialized as UTC ISO-8601.
- `MemoModelPost.createdDateTime` is populated from `Post.tx.seen`.
