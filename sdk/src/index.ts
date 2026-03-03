export { StableAMMPool } from "./pool";
export { getD, getY, quoteSwap, virtualPrice, scale, unscale } from "./math";
export type {
  PoolConfig,
  PoolStats,
  SwapParams,
  SwapQuote,
  AddLiquidityParams,
  RemoveLiquidityParams,
  RemoveLiquidityOneCoinParams,
} from "./types";

/** Base mainnet addresses for the Fluid USDC/USDT pool */
export const FLUID_POOL_ADDRESSES = {
  BASE_MAINNET: {
    USDC: "0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913",
    USDT: "0xfde4C96c8593536E31F229EA8f37b2ADa2699bb2",
    // Filled in after deployment:
    POOL: process.env.FLUID_POOL_ADDRESS ?? "",
    FACTORY: process.env.FLUID_FACTORY_ADDRESS ?? "",
  },
} as const;
