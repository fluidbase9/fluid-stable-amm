/**
 * TypeScript mirror of StableMath.sol — off-chain quote computation
 * Uses native BigInt for full precision; no floating point in critical paths.
 */

const N_COINS = 2n;
const A_PRECISION = 100n;
const MAX_ITERATIONS = 255;

/**
 * Compute the StableSwap invariant D (Newton-Raphson, n=2)
 * @param xp Scaled token balances (18 decimals)
 * @param amp  Amplification factor (A * A_PRECISION, e.g. 100*100=10000)
 */
export function getD(xp: [bigint, bigint], amp: bigint): bigint {
  const S = xp[0] + xp[1];
  if (S === 0n) return 0n;

  let D = S;
  const Ann = amp * N_COINS;

  for (let i = 0; i < MAX_ITERATIONS; i++) {
    let D_P = D;
    D_P = (D_P * D) / (xp[0] * N_COINS + 1n);
    D_P = (D_P * D) / (xp[1] * N_COINS + 1n);

    const Dprev = D;
    D =
      ((Ann * S) / A_PRECISION + D_P * N_COINS) *
      D /
      (((Ann - A_PRECISION) * D) / A_PRECISION + (N_COINS + 1n) * D_P);

    const diff = D > Dprev ? D - Dprev : Dprev - D;
    if (diff <= 1n) break;
  }
  return D;
}

/**
 * Compute the new balance of token j after swapping token i in
 * @param i  Index of token in (0 or 1)
 * @param j  Index of token out (0 or 1)
 * @param x  New balance of token i (after adding amountIn, scaled)
 * @param xp Current scaled balances
 * @param amp Amplification factor
 */
export function getY(
  i: number,
  j: number,
  x: bigint,
  xp: [bigint, bigint],
  amp: bigint
): bigint {
  if (i === j) throw new Error("StableMath: same index");
  if (i >= 2 || j >= 2) throw new Error("StableMath: index out of range");

  const D = getD(xp, amp);
  const Ann = amp * N_COINS;

  let c = (D * D) / (x * N_COINS);
  c = (c * D) / ((Ann * N_COINS) / A_PRECISION);

  const b = x + (D * A_PRECISION) / Ann;

  let y = D;
  for (let k = 0; k < MAX_ITERATIONS; k++) {
    const yPrev = y;
    y = (y * y + c) / (2n * y + b - D);
    const diff = y > yPrev ? y - yPrev : yPrev - y;
    if (diff <= 1n) break;
  }
  return y;
}

/** Scale amount to 18 decimals */
export function scale(amount: bigint, decimals: number): bigint {
  if (decimals === 18) return amount;
  return amount * 10n ** BigInt(18 - decimals);
}

/** Unscale 18-decimal amount back to token decimals */
export function unscale(amount: bigint, decimals: number): bigint {
  if (decimals === 18) return amount;
  return amount / 10n ** BigInt(18 - decimals);
}

/**
 * Quote a swap: returns { amountOut, fee, priceImpact }
 */
export function quoteSwap(
  amountIn: bigint,
  tokenInIndex: 0 | 1,
  reserve0: bigint,
  reserve1: bigint,
  amp: bigint,          // A * A_PRECISION
  swapFeeBps: bigint,   // e.g. 4n
  decimals0: number,
  decimals1: number
): { amountOut: bigint; fee: bigint; priceImpact: number } {
  const xp: [bigint, bigint] = [
    scale(reserve0, decimals0),
    scale(reserve1, decimals1),
  ];

  const decIn  = tokenInIndex === 0 ? decimals0 : decimals1;
  const decOut = tokenInIndex === 0 ? decimals1 : decimals0;
  const j: 0 | 1 = tokenInIndex === 0 ? 1 : 0;

  const scaledIn = scale(amountIn, decIn);
  const xNew = xp[tokenInIndex] + scaledIn;
  const yNew = getY(tokenInIndex, j, xNew, xp, amp);

  const dy = xp[j] - yNew - 1n;
  const fee = (dy * swapFeeBps) / 10000n;
  const net = dy - fee;

  const amountOut = unscale(net, decOut);

  // Price impact: (spot - effective) / spot
  // Spot price ~= 1 for stablecoins; use D calculation
  const D = getD(xp, amp);
  const xpNew: [bigint, bigint] = [...xp];
  xpNew[tokenInIndex] = xNew;
  const D2 = getD(xpNew, amp);
  const priceImpact = D2 === 0n ? 0 : Number((D2 - D) * 10000n / D) / 10000;

  return { amountOut, fee: unscale(fee, decOut), priceImpact };
}

/**
 * Compute virtual price = D / lpSupply
 */
export function virtualPrice(
  reserve0: bigint,
  reserve1: bigint,
  lpSupply: bigint,
  amp: bigint,
  decimals0: number,
  decimals1: number
): bigint {
  if (lpSupply === 0n) return 10n ** 18n;
  const xp: [bigint, bigint] = [scale(reserve0, decimals0), scale(reserve1, decimals1)];
  const D = getD(xp, amp);
  return (D * 10n ** 18n) / lpSupply;
}
