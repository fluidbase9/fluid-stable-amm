export interface PoolConfig {
  poolAddress: string;
  token0: string;
  token1: string;
  lpToken: string;
  ampFactor: bigint;
  swapFee: bigint;   // in bps
  adminFee: bigint;  // % of swap fee
}

export interface PoolStats {
  reserve0: bigint;
  reserve1: bigint;
  lpSupply: bigint;
  virtualPrice: bigint;
  ampFactor: bigint;
  swapFee: bigint;
  adminFee: bigint;
  tvlUSD?: number;
}

export interface SwapParams {
  tokenIn: 0 | 1;
  tokenOut: 0 | 1;
  amountIn: bigint;
  minOut: bigint;
  to: string;
  deadline?: number;
}

export interface AddLiquidityParams {
  amounts: [bigint, bigint];
  minLpOut: bigint;
  to: string;
  deadline?: number;
}

export interface RemoveLiquidityParams {
  lpAmount: bigint;
  minAmounts: [bigint, bigint];
  to: string;
  deadline?: number;
}

export interface RemoveLiquidityOneCoinParams {
  lpAmount: bigint;
  tokenIndex: 0 | 1;
  minOut: bigint;
  to: string;
  deadline?: number;
}

export interface SwapQuote {
  amountOut: bigint;
  fee: bigint;
  priceImpact: number;  // 0–1 (e.g. 0.001 = 0.1%)
  minReceived: bigint;  // after slippage tolerance
}
