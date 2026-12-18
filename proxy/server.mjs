// The fork's public door. It forwards ordinary JSON-RPC to the node, refuses the node's cheat methods and unsigned
// sends, pads gas estimates, hands out test funds and serves the deployment manifest.
import { createServer } from 'node:http'
import { readFile } from 'node:fs/promises'

const NODE = process.env.NODE_RPC ?? 'http://anvil:8545'
const PORT = Number(process.env.PORT ?? 8545)
const DATA_DIR = process.env.DATA_DIR ?? '/data'
// The node estimates gas with the previous block's time. A call that stores the block time, or accrues interest
// since it, then needs a little more than the estimate when it is mined, so every estimate is raised.
const GAS_PAD_PERCENT = BigInt(process.env.GAS_PAD_PERCENT ?? 30)
const FAUCET_COOLDOWN_MS = Number(process.env.FAUCET_COOLDOWN_SECONDS ?? 30) * 1000

// What one faucet request adds to a wallet.
const FAUCET_ETH = 10n * 10n ** 18n
const FAUCET_TOKENS = [
  { symbol: 'USDC', address: '0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913', amount: 100_000n * 10n ** 6n },
  { symbol: 'WETH', address: '0x4200000000000000000000000000000000000006', amount: 50n * 10n ** 18n },
  { symbol: 'cbBTC', address: '0xcbB7C0000aB88B473b1f5aFd9ef808440eed33Bf', amount: 2n * 10n ** 8n },
]

// Methods that change the chain without a signature, or let a caller act as someone else.
const REFUSED = [
  /^anvil_/, /^evm_/, /^hardhat_/, /^miner_/, /^personal_/, /^wallet_/, /^admin_/,
  /^eth_sendTransaction$/, /^eth_sendUnsignedTransaction$/, /^eth_sign/, /^eth_accounts$/, /^debug_setHead$/,
]
const refused = (method) => typeof method !== 'string' || REFUSED.some((rule) => rule.test(method))

const CORS = {
  'access-control-allow-origin': '*',
  'access-control-allow-methods': 'GET, POST, OPTIONS',
  'access-control-allow-headers': 'content-type',
}

async function node(method, params = []) {
  const response = await fetch(NODE, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ jsonrpc: '2.0', id: 1, method, params }),
  })
  const body = await response.json()
  if (body.error) throw new Error(`${method}: ${body.error.message}`)
  return body.result
}

// A call that names no contract runs the code it carries. Twice the node stopped answering seconds after such a
// call overflowed its stack, so the door refuses them. Gas estimates for deployments still pass.
const carriesCode = (request) => request?.method === 'eth_call' && !request.params?.[0]?.to

async function forward(request) {
  if (refused(request?.method)) {
    return { jsonrpc: '2.0', id: request?.id ?? null, error: { code: -32601, message: `Method ${request?.method} is not available on this fork` } }
  }
  if (carriesCode(request)) {
    return { jsonrpc: '2.0', id: request.id ?? null, error: { code: -32602, message: 'eth_call without a "to" address is not available on this fork' } }
  }
  const response = await fetch(NODE, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify(request),
  })
  const body = await response.json()
  if (request.method === 'eth_estimateGas' && typeof body.result === 'string') {
    body.result = '0x' + ((BigInt(body.result) * (100n + GAS_PAD_PERCENT)) / 100n).toString(16)
  }
  return body
}

const lastFaucet = new Map()

async function faucet(address) {
  if (!/^0x[0-9a-fA-F]{40}$/.test(address ?? '')) return [400, { error: 'Give a wallet address: /faucet?address=0x…' }]
  const key = address.toLowerCase()
  const wait = (lastFaucet.get(key) ?? 0) + FAUCET_COOLDOWN_MS - Date.now()
  if (wait > 0) return [429, { error: `This wallet was funded a moment ago; try again in ${Math.ceil(wait / 1000)} s` }]
  lastFaucet.set(key, Date.now())
  const eth = BigInt(await node('eth_getBalance', [address, 'latest'])) + FAUCET_ETH
  await node('anvil_setBalance', [address, '0x' + eth.toString(16)])
  const balances = { ETH: eth.toString() }
  for (const token of FAUCET_TOKENS) {
    const data = '0x70a08231' + key.slice(2).padStart(64, '0')
    const balance = BigInt(await node('eth_call', [{ to: token.address, data }, 'latest'])) + token.amount
    await node('anvil_dealERC20', [address, token.address, '0x' + balance.toString(16)])
    balances[token.symbol] = balance.toString()
  }
  return [200, { address, balances }]
}

const json = (response, status, body) => {
  response.writeHead(status, { 'content-type': 'application/json', ...CORS })
  response.end(JSON.stringify(body))
}

createServer(async (request, response) => {
  try {
    const url = new URL(request.url, 'http://fork')
    if (request.method === 'OPTIONS') return response.writeHead(204, CORS).end()
    if (request.method === 'GET' && url.pathname === '/health') {
      // `fork` tells a deployment tool that this is the door of a fork and not an endpoint of real Base.
      const [block, chainId, metadata] = await Promise.all([node('eth_blockNumber'), node('eth_chainId'), node('anvil_metadata')])
      return json(response, 200, { block: Number(block), chainId: Number(chainId), fork: true, instance: metadata.instanceId })
    }
    if (request.method === 'GET' && url.pathname === '/deployment.json') {
      const manifest = await readFile(`${DATA_DIR}/deployment.json`, 'utf8').catch(() => null)
      if (manifest === null) return json(response, 404, { error: 'Kittycorn is not deployed on this fork yet' })
      response.writeHead(200, { 'content-type': 'application/json', ...CORS })
      return response.end(manifest)
    }
    if (url.pathname === '/faucet') return json(response, ...(await faucet(url.searchParams.get('address'))))
    if (request.method !== 'POST') return json(response, 404, { error: 'POST JSON-RPC to /, or GET /health, /deployment.json, /faucet?address=0x…' })
    let text = ''
    for await (const chunk of request) text += chunk
    const body = JSON.parse(text)
    json(response, 200, Array.isArray(body) ? await Promise.all(body.map(forward)) : await forward(body))
  } catch (error) {
    json(response, 502, { jsonrpc: '2.0', id: null, error: { code: -32000, message: String(error.message ?? error) } })
  }
}).listen(PORT, () => console.log(`fork door on :${PORT}, node ${NODE}, gas estimates +${GAS_PAD_PERCENT}%`))
