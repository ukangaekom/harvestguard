const { ethers } = window;

let provider;
let signer;
let addresses;
let hook;
let oracle;
let compliance;
let vault;
let rwaToken;
let quoteToken;
let swapRouter;
let poolId;
let rwaDecimals = 18;
let quoteDecimals = 18;
let rwaIsCurrency0 = true;

const hookAbi = [
  'function getAnchor(bytes32) view returns (uint256 anchorPriceX18,uint256 poolPriceX18,uint256 deviationBps,uint16 bandBps,bool stale,bool inRedemptionWindow)',
  'function quoteFee(bytes32,bool) view returns (uint24 fee,bool towardAnchor)',
  'function scheduleRedemption(bytes32,uint64,uint256)',
  'function owner() view returns(address)',
  'function trustedRouter(address) view returns(bool)'
];
const oracleAbi = [
  'function latestReference() view returns(uint256 priceX18,uint256 updatedAt)',
  'function pushReference(uint256,bytes32)'
];
const complianceAbi = [
  'function isAllowed(address) view returns(bool)',
  'function setAllowed(address,bool)'
];
const vaultAbi = [
  'function liquidity() view returns(uint128)',
  'function needsRebalance() view returns(bool)',
  'function rebalance()'
];
const erc20Abi = [
  'function balanceOf(address) view returns(uint256)',
  'function allowance(address,address) view returns(uint256)',
  'function approve(address,uint256) returns(bool)',
  'function decimals() view returns(uint8)'
];
const swapRouterAbi = [
  'function swap((address currency0,address currency1,uint24 fee,int24 tickSpacing,address hooks) key,(bool zeroForOne,int256 amountSpecified,uint160 sqrtPriceLimitX96) params,(bool takeClaims,bool settleUsingBurn) testSettings,bytes hookData) payable'
];

const DYNAMIC_FEE = 8388608;
const TICK_SPACING = 10;
const MIN_SQRT_PRICE_PLUS_ONE = 4295128740n;
const MAX_SQRT_PRICE_MINUS_ONE = 1461446703485210103287273052203988822378723970341n;
const ZERO_ADDRESS = ethers.ZeroAddress;

const $ = id => document.getElementById(id);
const fmt = (value, decimals = 18) => Number(ethers.formatUnits(value, decimals)).toLocaleString(undefined, { maximumFractionDigits: 4 });
const fee = value => (Number(value) / 10000).toFixed(2) + '%';
const isConfigured = address => address && address !== ZERO_ADDRESS;

async function load() {
  try {
    const net = await provider.getNetwork();
    const chainId = net.chainId.toString();
    $('chain').textContent = chainId;

    const response = await fetch('../deployments/' + chainId + '.json');
    if (!response.ok) throw new Error('No deployment manifest for chain ' + chainId);
    addresses = await response.json();
    poolId = addresses.poolId;
    rwaIsCurrency0 = BigInt(addresses.rwaToken) < BigInt(addresses.quoteToken);

    hook = new ethers.Contract(addresses.hook, hookAbi, provider);
    oracle = new ethers.Contract(addresses.referenceOracle, oracleAbi, provider);
    compliance = new ethers.Contract(addresses.compliance, complianceAbi, provider);
    vault = new ethers.Contract(addresses.issuerVault, vaultAbi, provider);
    rwaToken = new ethers.Contract(addresses.rwaToken, erc20Abi, provider);
    quoteToken = new ethers.Contract(addresses.quoteToken, erc20Abi, provider);
    swapRouter = isConfigured(addresses.swapRouter)
      ? new ethers.Contract(addresses.swapRouter, swapRouterAbi, provider)
      : null;

    [rwaDecimals, quoteDecimals] = await Promise.all([rwaToken.decimals(), quoteToken.decimals()]);
    $('addresses').textContent = 'Hook ' + addresses.hook.slice(0, 8) + '…' + addresses.hook.slice(-6);
    $('routerAddress').textContent = swapRouter
      ? addresses.swapRouter.slice(0, 8) + '…' + addresses.swapRouter.slice(-6)
      : 'not configured';

    await refresh();
    $('notice').textContent = 'Connected to chain ' + chainId + '. Live contract state loaded.';
  } catch (error) {
    $('notice').textContent = 'No deployment manifest for this network. Switch MetaMask to Sepolia or Anvil.';
    console.error(error);
  }
}

async function refresh() {
  if (!hook) return;
  try {
    const [anchor, reference, feeSell, feeBuy, liquidity, needsRebalance] = await Promise.all([
      hook.getAnchor(poolId),
      oracle.latestReference(),
      hook.quoteFee(poolId, rwaIsCurrency0),
      hook.quoteFee(poolId, !rwaIsCurrency0),
      vault.liquidity(),
      vault.needsRebalance()
    ]);

    $('nav').textContent = fmt(reference[0], 18) + ' quote/RWA';
    $('updated').textContent = 'Updated ' + new Date(Number(reference[1]) * 1000).toLocaleString();
    $('poolPrice').textContent = fmt(anchor.poolPriceX18, 18) + ' quote/RWA';
    $('deviation').textContent = 'Deviation ' + anchor.deviationBps + ' bps';
    $('status').textContent = anchor.stale ? 'Circuit breaker' : 'Trading active';
    $('mode').textContent = anchor.inRedemptionWindow ? 'Redemption window' : 'Normal band · ' + anchor.bandBps + ' bps';
    $('liquidity').textContent = fmt(liquidity, rwaDecimals) + ' LP';
    $('vaultState').textContent = needsRebalance ? 'Rebalance available' : 'Centered on anchor';
    $('band').textContent = '± ' + anchor.bandBps + ' bps';
    $('feeSell').textContent = fee(feeSell[0]);
    $('feeBuy').textContent = fee(feeBuy[0]);

    if (swapRouter) {
      $('routerStatus').textContent = (await hook.trustedRouter(addresses.swapRouter)) ? 'Trusted' : 'Not trusted';
    } else {
      $('routerStatus').textContent = 'Unavailable';
    }

    if (signer) await refreshWalletState();
  } catch (error) {
    $('notice').textContent = 'Unable to read the pool. Check the selected network and RPC.';
    console.error(error);
  }
}

async function refreshWalletState() {
  const account = await signer.getAddress();
  const [rwaBalance, quoteBalance, allowed] = await Promise.all([
    rwaToken.balanceOf(account),
    quoteToken.balanceOf(account),
    compliance.isAllowed(account)
  ]);
  $('rwaBalance').textContent = fmt(rwaBalance, rwaDecimals) + ' hTBILL';
  $('quoteBalance').textContent = fmt(quoteBalance, quoteDecimals) + ' USDC';
  $('eligibility').textContent = allowed ? 'Wallet approved' : 'Wallet not approved';
  $('eligibility').className = allowed ? 'pill good' : 'pill warning';
}

async function tx(contract, method, args) {
  try {
    $('notice').textContent = 'Waiting for wallet confirmation…';
    const transaction = await contract.connect(signer)[method](...args);
    $('notice').textContent = 'Transaction sent: ' + transaction.hash.slice(0, 12) + '…';
    await transaction.wait();
    await refresh();
    $('notice').textContent = 'Transaction confirmed on chain ' + $('chain').textContent + '.';
  } catch (error) {
    $('notice').textContent = error.shortMessage || error.reason || error.info?.error?.message || 'Transaction rejected';
    console.error(error);
  }
}

async function swap(sellRwa) {
  if (!signer || !swapRouter) {
    $('notice').textContent = 'Connect to a manifest with a configured swap router first.';
    return;
  }

  try {
    const value = $('swapAmount').value.trim();
    if (!value || Number(value) <= 0) throw new Error('Enter a positive exact-input amount.');

    const account = await signer.getAddress();
    const tokenIn = sellRwa ? rwaToken : quoteToken;
    const decimals = sellRwa ? rwaDecimals : quoteDecimals;
    const amountIn = ethers.parseUnits(value, decimals);
    const allowance = await tokenIn.allowance(account, addresses.swapRouter);

    if (allowance < amountIn) {
      $('notice').textContent = 'Approve the router in MetaMask…';
      const approval = await tokenIn.connect(signer).approve(addresses.swapRouter, ethers.MaxUint256);
      await approval.wait();
    }

    const currency0 = rwaIsCurrency0 ? addresses.rwaToken : addresses.quoteToken;
    const currency1 = rwaIsCurrency0 ? addresses.quoteToken : addresses.rwaToken;
    const zeroForOne = sellRwa ? rwaIsCurrency0 : !rwaIsCurrency0;
    const key = {
      currency0,
      currency1,
      fee: DYNAMIC_FEE,
      tickSpacing: TICK_SPACING,
      hooks: addresses.hook
    };
    const params = {
      zeroForOne,
      amountSpecified: -amountIn,
      sqrtPriceLimitX96: zeroForOne ? MIN_SQRT_PRICE_PLUS_ONE : MAX_SQRT_PRICE_MINUS_ONE
    };

    $('notice').textContent = 'Confirm the swap in MetaMask…';
    const transaction = await swapRouter.connect(signer).swap(
      key,
      params,
      { takeClaims: false, settleUsingBurn: false },
      '0x'
    );
    $('notice').textContent = 'Swap sent: ' + transaction.hash.slice(0, 12) + '…';
    await transaction.wait();
    await refresh();
    $('notice').textContent = 'Swap confirmed on chain ' + $('chain').textContent + '.';
  } catch (error) {
    $('notice').textContent = error.shortMessage || error.reason || error.info?.error?.message || error.message || 'Swap rejected';
    console.error(error);
  }
}

async function setAllowed(value) {
  if (!signer) return;
  const account = $('addressInput').value.trim();
  if (!ethers.isAddress(account)) {
    $('notice').textContent = 'Enter a valid wallet address.';
    return;
  }
  await tx(new ethers.Contract(addresses.compliance, complianceAbi, signer), 'setAllowed', [account, value]);
}

$('connect').onclick = async () => {
  if (!window.ethereum) {
    $('notice').textContent = 'Install a browser wallet such as MetaMask.';
    return;
  }
  provider = new ethers.BrowserProvider(window.ethereum);
  await provider.send('eth_requestAccounts', []);
  signer = await provider.getSigner();
  const account = await signer.getAddress();
  $('connect').textContent = account.slice(0, 6) + '…' + account.slice(-4);
  await load();
};

$('refresh').onclick = refresh;
$('pushNav').onclick = async () => {
  if (!signer) return;
  const price = ethers.parseUnits($('navInput').value, 18);
  await tx(new ethers.Contract(addresses.referenceOracle, oracleAbi, signer), 'pushReference', [price, ethers.ZeroHash]);
};
$('allow').onclick = () => setAllowed(true);
$('deny').onclick = () => setAllowed(false);
$('rebalance').onclick = () => tx(new ethers.Contract(addresses.issuerVault, vaultAbi, signer), 'rebalance', []);
$('schedule').onclick = async () => {
  const time = Math.floor(Date.now() / 1000) + 86400;
  await tx(new ethers.Contract(addresses.hook, hookAbi, signer), 'scheduleRedemption', [addresses.poolId, time, ethers.parseUnits('1.0', 18)]);
};
$('sellRwa').onclick = () => swap(true);
$('buyRwa').onclick = () => swap(false);
