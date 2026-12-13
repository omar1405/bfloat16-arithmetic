// Add two binary floats with gradual underflow and round to nearest, ties to even.
// The default parameters select FP32. Invert b's sign externally for subtraction.
module fp_add #(
    parameter integer EXP_W = 8,
    parameter integer FRAC_W = 23,
    parameter integer LATENCY = 5
) (
    input wire clk,
    input wire rst,
    input wire s_valid,
    input wire [EXP_W+FRAC_W:0] a,
    input wire [EXP_W+FRAC_W:0] b,
    output wire m_valid,
    output wire [EXP_W+FRAC_W:0] result,
    output wire [3:0] flags
);
    localparam integer OUT_W = EXP_W+FRAC_W+1;
    localparam integer SUM_W = FRAC_W+5;
    localparam integer SCALE_W = EXP_W+3;
    localparam signed [SCALE_W-1:0] BIAS = (1 << (EXP_W-1)) - 1;
    localparam signed [SCALE_W-1:0] ONE = 1;
    localparam integer ALIGN_REG = LATENCY > 1 ? 1 : 0;
    localparam integer SUM_REG = LATENCY > 2 ? 1 : 0;
    localparam integer NORM_REG = LATENCY > 3 ? 1 : 0;
    localparam integer SWAP_REG = LATENCY > 4 ? 1 : 0;
    localparam integer OUTPUT_REG = LATENCY - SWAP_REG - ALIGN_REG - SUM_REG - NORM_REG;
    localparam [OUT_W-1:0] QNAN = {1'b0, {EXP_W{1'b1}}, 1'b1, {(FRAC_W-1){1'b0}}};

    wire sign_a, sign_b, exp_zero_a, exp_zero_b, exp_ones_a, exp_ones_b;
    wire [EXP_W-1:0] exp_a, exp_b, eff_a, eff_b, exp_big, exp_small, gap;
    wire [FRAC_W-1:0] frac_a, frac_b;
    wire [FRAC_W:0] sig_a, sig_b, sig_big, sig_small;
    wire frac_zero_a, frac_zero_b, nan_a, nan_b, inf_a, inf_b;
    wire invalid, nan, inf, inf_sign, opposite, a_is_big, big_sign, sign;
    wire [SUM_W-1:0] unshifted, aligned, big, aligned_next, big_next;
    wire signed [SCALE_W-1:0] exp_top, exp_align, exp_sum;
    wire [FRAC_W:0] sig_big_swap, sig_small_swap;
    wire [EXP_W-1:0] gap_swap;
    wire signed [SCALE_W-1:0] exp_swap;
    wire sign_swap, opposite_swap, nan_swap, invalid_swap, inf_swap, inf_sign_swap;
    wire swap_valid, align_valid, sum_valid, pack_valid;
    wire nan_pack, invalid_pack, inf_pack, inf_sign_pack;
    wire sign_align, opposite_align, nan_align, invalid_align, inf_align, inf_sign_align;
    wire sign_sum, nan_sum, invalid_sum, inf_sum, inf_sign_sum, sum_sign;
    wire [SUM_W-1:0] sum, sum_next;
    wire [OUT_W-1:0] finite_result, selected;
    wire [3:0] finite_flags, selected_flags;

    assign {sign_a, exp_a, frac_a} = a;
    assign {sign_b, exp_b, frac_b} = b;
    assign exp_zero_a = !(|exp_a);
    assign exp_zero_b = !(|exp_b);
    assign exp_ones_a = &exp_a;
    assign exp_ones_b = &exp_b;
    assign frac_zero_a = !(|frac_a);
    assign frac_zero_b = !(|frac_b);
    assign nan_a = exp_ones_a && !frac_zero_a;
    assign nan_b = exp_ones_b && !frac_zero_b;
    assign inf_a = exp_ones_a && frac_zero_a;
    assign inf_b = exp_ones_b && frac_zero_b;
    assign opposite = sign_a ^ sign_b;
    assign invalid = (nan_a && !frac_a[FRAC_W-1]) || (nan_b && !frac_b[FRAC_W-1])
                   || (inf_a && inf_b && opposite);
    assign nan = invalid || nan_a || nan_b;
    assign inf = inf_a || inf_b;
    assign inf_sign = inf_a ? sign_a : sign_b;

    assign eff_a = exp_zero_a ? {{(EXP_W-1){1'b0}}, 1'b1} : exp_a;
    assign eff_b = exp_zero_b ? {{(EXP_W-1){1'b0}}, 1'b1} : exp_b;
    assign sig_a = {!exp_zero_a, frac_a};
    assign sig_b = {!exp_zero_b, frac_b};
    assign a_is_big = (eff_a > eff_b) || ((eff_a == eff_b) && (sig_a >= sig_b));
    assign exp_big = a_is_big ? eff_a : eff_b;
    assign exp_small = a_is_big ? eff_b : eff_a;
    assign sig_big = a_is_big ? sig_a : sig_b;
    assign sig_small = a_is_big ? sig_b : sig_a;
    assign big_sign = a_is_big ? sign_a : sign_b;
    assign sign = (opposite && (eff_a == eff_b) && (sig_a == sig_b)) ? 1'b0 : big_sign;
    assign exp_top = $signed({{(SCALE_W-EXP_W){1'b0}}, exp_big}) - BIAS + ONE;
    assign gap = exp_big - exp_small;
    fp_delay #(.W(2*(FRAC_W+1)+EXP_W+SCALE_W+6), .LATENCY(SWAP_REG)) swap_stage (
        .clk(clk), .rst(rst), .s_valid(s_valid),
        .s_data({sig_big,sig_small,gap,exp_top,sign,opposite,nan,invalid,inf,inf_sign}),
        .m_valid(swap_valid),
        .m_data({sig_big_swap,sig_small_swap,gap_swap,exp_swap,sign_swap,opposite_swap,nan_swap,
                 invalid_swap,inf_swap,inf_sign_swap})
    );
    assign big = {1'b0, sig_big_swap, 3'b000};
    assign unshifted = {1'b0, sig_small_swap, 3'b000};
    fp_shift_right_jam #(.W(SUM_W), .SHIFT_W(EXP_W)) align_small (
        .value(unshifted), .distance(gap_swap), .shifted(aligned)
    );

    fp_delay #(.W(2*SUM_W+SCALE_W+6), .LATENCY(ALIGN_REG)) align_stage (
        .clk(clk), .rst(rst), .s_valid(swap_valid),
        .s_data({big,aligned,exp_swap,sign_swap,opposite_swap,nan_swap,invalid_swap,inf_swap,
                 inf_sign_swap}), .m_valid(align_valid),
        .m_data({big_next,aligned_next,exp_align,sign_align,opposite_align,nan_align,
                 invalid_align,inf_align,inf_sign_align})
    );
    assign sum = opposite_align ? big_next - aligned_next : big_next + aligned_next;
    fp_delay #(.W(SUM_W+SCALE_W+5), .LATENCY(SUM_REG)) sum_stage (
        .clk(clk), .rst(rst), .s_valid(align_valid),
        .s_data({sum,exp_align,sign_align,nan_align,invalid_align,inf_align,inf_sign_align}),
        .m_valid(sum_valid), .m_data({sum_next,exp_sum,sign_sum,nan_sum,invalid_sum,inf_sum,inf_sign_sum})
    );
    assign sum_sign = sign_sum;

    fp_round #(
        .EXP_W(EXP_W), .FRAC_W(FRAC_W), .IN_W(SUM_W), .TAG_W(4), .NORM_REG(NORM_REG)
    ) pack (
        .clk(clk), .rst(rst), .s_valid(sum_valid),
        .s_tag({nan_sum,invalid_sum,inf_sum,inf_sign_sum}), .m_valid(pack_valid),
        .m_tag({nan_pack,invalid_pack,inf_pack,inf_sign_pack}),
        .sign(sum_sign), .magnitude(sum_next), .exp_top(exp_sum),
        .result(finite_result), .flags(finite_flags)
    );
    assign selected = nan_pack ? QNAN
                    : inf_pack ? {inf_sign_pack, {EXP_W{1'b1}}, {FRAC_W{1'b0}}}
                    : finite_result;
    assign selected_flags = nan_pack ? {invalid_pack, 3'b000}
                          : inf_pack ? 4'b0000 : finite_flags;
    fp_delay #(.W(OUT_W+4), .LATENCY(OUTPUT_REG)) output_stage (
        .clk(clk), .rst(rst), .s_valid(pack_valid),
        .s_data({selected,selected_flags}), .m_valid(m_valid), .m_data({result,flags})
    );
endmodule
