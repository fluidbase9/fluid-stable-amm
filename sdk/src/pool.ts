import type { PublicClient, WalletClient, Address } from "viem";
import { quoteSwap, virtualPrice, scale } from "./math";
import type {
  PoolConfig,
  PoolStats,
  SwapParams,
  SwapQuote,
  AddLiquidityParams,
  RemoveLiquidityParams,
  RemoveLiquidityOneCoinParams,
} from "./types";

// Minimal ABI for StableAMM
const POOL_ABI = [
  {
    name: "getReserves",
    type: "function",
    stateMutability: "view",
    inputs: [],
    outputs: [{ name: "reserve0", type: "uint256" }, { name: "reserve1", type: "uint256" }],
  },
  {
    name: "getVirtualPrice",
    type: "function",
    stateMutability: "view",
    inputs: [],
    outputs: [{ type: "uint256" }],
  },
  {
    name: "getAmountOut",
    type: "function",
    stateMutability: "view",
    inputs: [{ type: "uint8" }, { type: "uint8" }, { type: "uint256" }],
    outputs: [{ type: "uint256" }],
  },
  {
    name: "ampFactor",
    type: "function",
    stateMutability: "view",
    inputs: [],
    outputs: [{ type: "uint256" }],
  },
  {
    name: "swapFee",
    type: "function",
    stateMutability: "view",
    inputs: [],
    outputs: [{ type: "uint256" }],
  },
  {
    name: "adminFee",
    type: "function",
    stateMutability: "view",
    inputs: [],
    outputs: [{ type: "uint256" }],
  },
  {
    name: "swap",
    type: "function",
    stateMutability: "nonpayable",
    inputs: [
      { name: "i", type: "uint8" },
      { name: "j", type: "uint8" },
      { name: "amountIn", type: "uint256" },
      { name: "minOut", type: "uint256" },
      { name: "to", type: "address" },
      { name: "deadline", type: "uint256" },
    ],
    outputs: [{ type: "uint256" }],
  },
  {
    name: "addLiquidity",
    type: "function",
    stateMutability: "nonpayable",
    inputs: [
      { name: "amounts", type: "uint256[2]" },
      { name: "minLpOut", type: "uint256" },
      { name: "to", type: "address" },
      { name: "deadline", type: "uint256" },
    ],
    outputs: [{ type: "uint256" }],
  },
  {
    name: "removeLiquidity",
    type: "function",
    stateMutability: "nonpayable",
    inputs: [
      { name: "lpAmount", type: "uint256" },
      { name: "minAmounts", type: "uint256[2]" },
      { name: "to", type: "address" },
      { name: "deadline", type: "uint256" },
    ],
    outputs: [{ type: "uint256[2]" }],
  },
  {
    name: "removeLiquidityOneCoin",
    type: "function",
    stateMutability: "nonpayable",
    inputs: [
      { name: "lpAmount", type: "uint256" },
      { name: "i", type: "uint8" },
      { name: "minOut", type: "uint256" },
      { name: "to", type: "address" },
      { name: "deadline", type: "uint256" },
    ],
    outputs: [{ type: "uint256" }],
  },
] as const;

const ERC20_ABI = [
  {
    name: "approve",
    type: "function",
    stateMutability: "nonpayable",
    inputs: [{ name: "spender", type: "address" }, { name: "amount", type: "uint256" }],
    outputs: [{ type: "bool" }],
  },
  {
    name: "balanceOf",
    type: "function",
    stateMutability: "view",
    inputs: [{ name: "account", type: "address" }],
    outputs: [{ type: "uint256" }],
  },
  {
    name: "totalSupply",
    type: "function",
    stateMutability: "view",
    inputs: [],
    outputs: [{ type: "uint256" }],
  },
] as const;

export class StableAMMPool {
  private readonly config: PoolConfig;
  private readonly publicClient: PublicClient;
  private walletClient?: WalletClient;

  // USDC and USDT are both 6 decimals on Base
  private readonly decimals0: number;
  private readonly decimals1: number;

  constructor(
    config: PoolConfig,
    publicClient: PublicClient,
    walletClient?: WalletClient,
    decimals0 = 6,
    decimals1 = 6
  ) {
    this.config = config;
    this.publicClient = publicClient;
    this.walletClient = walletClient;
    this.decimals0 = decimals0;
    this.decimals1 = decimals1;
  }

  // ─── Read ─────────────────────────────────────────────────────────────────

  async getPoolStats(): Promise<PoolStats> {
    const poolAddr = this.config.poolAddress as Address;
    const lpAddr = this.config.lpToken as Address;

    const [reserves, amp, fee, adminFee, lpSupply, vp] = await Promise.all([
      this.publicClient.readContract({ address: poolAddr, abi: POOL_ABI, functionName: "getReserves" }),
      this.publicClient.readContract({ address: poolAddr, abi: POOL_ABI, functionName: "ampFactor" }),
      this.publicClient.readContract({ address: poolAddr, abi: POOL_ABI, functionName: "swapFee" }),
      this.publicClient.readContract({ address: poolAddr, abi: POOL_ABI, functionName: "adminFee" }),
      this.publicClient.readContract({ address: lpAddr, abi: ERC20_ABI, functionName: "totalSupply" }),
      this.publicClient.readContract({ address: poolAddr, abi: POOL_ABI, functionName: "getVirtualPrice" }),
    ]);

    const [reserve0, reserve1] = reserves as [bigint, bigint];

    return {
      reserve0,
      reserve1,
      lpSupply: lpSupply as bigint,
      virtualPrice: vp as bigint,
      ampFactor: amp as bigint,
      swapFee: fee as bigint,
      adminFee: adminFee as bigint,
    };
  }

  /** Off-chain quote — no RPC call, instant */
  quoteSwap(
    amountIn: bigint,
    tokenInIndex: 0 | 1,
    reserve0: bigint,
    reserve1: bigint,
    slippageTolerance = 0.005 // 0.5%
  ): SwapQuote {
    const { amountOut, fee, priceImpact } = quoteSwap(
      amountIn,
      tokenInIndex,
      reserve0,
      reserve1,
      this.config.ampFactor * 100n, // amp * A_PRECISION
      this.config.swapFee,
      this.decimals0,
      this.decimals1
    );

    const slippageBps = BigInt(Math.floor(slippageTolerance * 10000));
    const minReceived = amountOut - (amountOut * slippageBps) / 10000n;

    return { amountOut, fee, priceImpact, minReceived };
  }

  /** On-chain quote */
  async getAmountOut(i: 0 | 1, j: 0 | 1, amountIn: bigint): Promise<bigint> {
    return this.publicClient.readContract({
      address: this.config.poolAddress as Address,
      abi: POOL_ABI,
      functionName: "getAmountOut",
      args: [i, j, amountIn],
    }) as Promise<bigint>;
  }

  async getLpBalance(account: string): Promise<bigint> {
    return this.publicClient.readContract({
      address: this.config.lpToken as Address,
      abi: ERC20_ABI,
      functionName: "balanceOf",
      args: [account as Address],
    }) as Promise<bigint>;
  }

  // ─── Write ────────────────────────────────────────────────────────────────

  private get wallet(): WalletClient {
    if (!this.walletClient) throw new Error("No wallet client provided");
    return this.walletClient;
  }

  async approveToken(tokenIndex: 0 | 1, amount: bigint): Promise<string> {
    const token = (tokenIndex === 0 ? this.config.token0 : this.config.token1) as Address;
    const [account] = await this.wallet.getAddresses();
    return this.wallet.writeContract({
      address: token,
      abi: ERC20_ABI,
      functionName: "approve",
      args: [this.config.poolAddress as Address, amount],
      account,
      chain: null,
    });
  }

  async swap(params: SwapParams): Promise<string> {
    const [account] = await this.wallet.getAddresses();
    const deadline = params.deadline ?? Math.floor(Date.now() / 1000) + 3600;
    return this.wallet.writeContract({
      address: this.config.poolAddress as Address,
      abi: POOL_ABI,
      functionName: "swap",
      args: [params.tokenIn, params.tokenOut, params.amountIn, params.minOut, params.to as Address, BigInt(deadline)],
      account,
      chain: null,
    });
  }

  async addLiquidity(params: AddLiquidityParams): Promise<string> {
    const [account] = await this.wallet.getAddresses();
    const deadline = params.deadline ?? Math.floor(Date.now() / 1000) + 3600;
    return this.wallet.writeContract({
      address: this.config.poolAddress as Address,
      abi: POOL_ABI,
      functionName: "addLiquidity",
      args: [params.amounts, params.minLpOut, params.to as Address, BigInt(deadline)],
      account,
      chain: null,
    });
  }

  async removeLiquidity(params: RemoveLiquidityParams): Promise<string> {
    const [account] = await this.wallet.getAddresses();
    const deadline = params.deadline ?? Math.floor(Date.now() / 1000) + 3600;
    return this.wallet.writeContract({
      address: this.config.poolAddress as Address,
      abi: POOL_ABI,
      functionName: "removeLiquidity",
      args: [params.lpAmount, params.minAmounts, params.to as Address, BigInt(deadline)],
      account,
      chain: null,
    });
  }

  async removeLiquidityOneCoin(params: RemoveLiquidityOneCoinParams): Promise<string> {
    const [account] = await this.wallet.getAddresses();
    const deadline = params.deadline ?? Math.floor(Date.now() / 1000) + 3600;
    return this.wallet.writeContract({
      address: this.config.poolAddress as Address,
      abi: POOL_ABI,
      functionName: "removeLiquidityOneCoin",
      args: [params.lpAmount, params.tokenIndex, params.minOut, params.to as Address, BigInt(deadline)],
      account,
      chain: null,
    });
  }
}
