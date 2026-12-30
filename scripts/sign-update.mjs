#!/usr/bin/env node
// Pure Node.js Ed25519 update-signing utility (RFC 8032 PureEdDSA).
// Interoperates directly with Apple CryptoKit Curve25519.Signing on macOS.
//
// Usage:
//   node scripts/sign-update.mjs keygen
//   node scripts/sign-update.mjs sign <file> [--key-env VAR | --key-file PATH] [--out PATH]
//   node scripts/sign-update.mjs verify <file> <sig-base64-or-file> <pubkey-base64>

import {
  createHash,
  createPrivateKey,
  createPublicKey,
  generateKeyPairSync,
  sign,
  verify,
} from 'node:crypto'
import { readFileSync, writeFileSync, existsSync } from 'node:fs'

function rawPublicKeyBase64(publicKeyObj) {
  // SPKI DER for Ed25519 has a 12-byte header followed by the 32-byte raw key.
  const der = publicKeyObj.export({ type: 'spki', format: 'der' })
  if (der.length !== 44) throw new Error(`Unexpected Ed25519 SPKI length: ${der.length}`)
  return der.subarray(12).toString('base64')
}

function publicKeyFromRawBase64(rawBase64) {
  const raw = Buffer.from(rawBase64.trim(), 'base64')
  if (raw.length !== 32) throw new Error(`Expected 32-byte Ed25519 public key, got ${raw.length}`)
  const spkiPrefix = Buffer.from('302a300506032b6570032100', 'hex')
  return createPublicKey({ key: Buffer.concat([spkiPrefix, raw]), format: 'der', type: 'spki' })
}

function privateKeyFromInput(input) {
  let trimmed = input.trim()
  if (trimmed.startsWith('{')) {
    const parsed = JSON.parse(trimmed)
    trimmed = String(parsed.privateKeyPem || parsed.privateKeyBase64 || '').trim()
  }
  if (trimmed.includes('BEGIN PRIVATE KEY')) {
    return createPrivateKey(trimmed)
  }
  const bytes = Buffer.from(trimmed, 'base64')
  if (bytes.length === 32) {
    // Raw 32-byte Ed25519 seed wrapped in PKCS#8 DER.
    const pkcs8Prefix = Buffer.from('302e020100300506032b657004220420', 'hex')
    return createPrivateKey({ key: Buffer.concat([pkcs8Prefix, bytes]), format: 'der', type: 'pkcs8' })
  }
  if (bytes.toString('utf8').includes('BEGIN PRIVATE KEY')) {
    return createPrivateKey(bytes.toString('utf8'))
  }
  return createPrivateKey({ key: bytes, format: 'der', type: 'pkcs8' })
}

function rawSeedBase64(privateKeyObj) {
  const der = privateKeyObj.export({ type: 'pkcs8', format: 'der' })
  if (der.length !== 48) throw new Error(`Unexpected Ed25519 PKCS#8 length: ${der.length}`)
  return der.subarray(16).toString('base64')
}

const [cmd, ...args] = process.argv.slice(2)

if (cmd === 'keygen') {
  const { publicKey, privateKey } = generateKeyPairSync('ed25519')
  const pubRaw = rawPublicKeyBase64(publicKey)
  const privRaw = rawSeedBase64(privateKey)
  console.log(
    JSON.stringify(
      {
        publicKeyBase64: pubRaw,
        privateKeyBase64: privRaw,
        privateKeyPem: privateKey.export({ type: 'pkcs8', format: 'pem' }),
      },
      null,
      2,
    ),
  )
} else if (cmd === 'sign') {
  const filePath = args[0]
  if (!filePath) throw new Error('Usage: sign <file> [--key-env VAR | --key-file PATH] [--out PATH]')
  let keyEnv = 'JARVIS_UPDATE_SIGNING_PRIVATE_KEY'
  let keyFile = ''
  let outPath = ''
  for (let i = 1; i < args.length; i++) {
    if (args[i] === '--key-env') keyEnv = args[++i]
    else if (args[i] === '--key-file') keyFile = args[++i]
    else if (args[i] === '--out') outPath = args[++i]
  }
  const keyText = keyFile ? readFileSync(keyFile, 'utf8') : process.env[keyEnv]
  if (!keyText) throw new Error(`Missing signing private key (${keyFile || keyEnv})`)
  const priv = privateKeyFromInput(keyText)
  const data = readFileSync(filePath)
  const sig = sign(null, data, priv).toString('base64')
  const sha256 = createHash('sha256').update(data).digest('hex')
  if (outPath) {
    writeFileSync(outPath, sig + '\n')
  } else {
    console.log(JSON.stringify({ signature: sig, sha256, bytes: data.length }))
  }
} else if (cmd === 'verify') {
  const [filePath, sigArg, pubBase64] = args
  if (!filePath || !sigArg || !pubBase64) {
    throw new Error('Usage: verify <file> <sig-base64-or-file> <pubkey-base64>')
  }
  const sigText = existsSync(sigArg) ? readFileSync(sigArg, 'utf8').trim() : sigArg.trim()
  const pub = publicKeyFromRawBase64(pubBase64)
  const data = readFileSync(filePath)
  const ok = verify(null, data, pub, Buffer.from(sigText, 'base64'))
  if (!ok) {
    console.error('Ed25519 signature verification FAILED')
    process.exit(1)
  }
  console.log('Ed25519 signature OK')
} else {
  console.error('Usage: sign-update.mjs <keygen|sign|verify> ...')
  process.exit(2)
}
