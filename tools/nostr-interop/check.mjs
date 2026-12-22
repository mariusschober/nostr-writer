// Checks events written by WriterNostr with nostr-tools, a separate implementation.
//
//   npm install --no-save --prefix /tmp/interop nostr-tools@2.26.1
//   NW_INTEROP_OUT=/tmp/interop/events.json swift test --package-path mac/Packages/WriterNostr --filter Interoperability
//   NODE_PATH=/tmp/interop/node_modules node tools/nostr-interop/check.mjs /tmp/interop/events.json
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { createRequire } from 'node:module'

const require = createRequire(import.meta.url)
const { verifyEvent, getEventHash, nip19, nip44, getPublicKey } = require('nostr-tools')
const data = JSON.parse(readFileSync(process.argv[2], 'utf8'))
const secret = nip19.decode(data.nsec).data
const author = getPublicKey(secret)
assert.equal(nip19.npubEncode(author), data.npub)

for (const name of ['article', 'draft']) {
  const event = JSON.parse(data[name])
  assert.equal(getEventHash(event), event.id, `${name} id`)
  assert.ok(verifyEvent(event), `${name} signature`)
}
const article = JSON.parse(data.article), draft = JSON.parse(data.draft)
assert.equal(article.content, data.content)

const address = nip19.decode(data.naddr).data
assert.deepEqual(address, { identifier: article.tags[0][1], pubkey: author, kind: 30023, relays: ['wss://relay.example/path?Q=1'] })
const exact = nip19.decode(data.nevent).data
assert.equal(exact.id, article.id)
assert.equal(exact.author, author)
assert.equal(exact.kind, 30023)

const inner = JSON.parse(nip44.v2.decrypt(draft.content, nip44.v2.utils.getConversationKey(secret, author)))
assert.deepEqual(Object.keys(inner).sort(), ['content', 'created_at', 'kind', 'pubkey', 'tags'])
assert.equal(inner.content, data.content)
console.log(`PASS: article and draft (${Buffer.byteLength(JSON.stringify(inner))} plaintext bytes) verify and decrypt in nostr-tools`)
