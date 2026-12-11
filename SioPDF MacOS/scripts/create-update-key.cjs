const { generateKeyPairSync, createPublicKey } = require('node:crypto')
const { mkdirSync, writeFileSync, readFileSync } = require('node:fs')
const { homedir } = require('node:os')
const path = require('node:path')

const file = path.join(homedir(), '.config', 'folio-pdf', 'release-key.pem')
try {
  mkdirSync(path.dirname(file), { recursive: true, mode: 0o700 })
  const { privateKey } = generateKeyPairSync('ed25519')
  writeFileSync(file, privateKey.export({ type: 'pkcs8', format: 'pem' }), { mode: 0o600, flag: 'wx' })
} catch (error) {
  if (error.code !== 'EEXIST') throw error
}
const key = createPublicKey(readFileSync(file))
console.log(key.export({ format: 'jwk' }).x)
