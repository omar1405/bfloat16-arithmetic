// Fused multiply-add: a * b + c with one rounding to nearest, ties to even.
// Invert c's sign externally for a * b - c, or a's sign for c - a * b.
//
// The three significands are normalized first, so a subnormal operand costs no
// precision. The exact product then sits in a frame with two zero bits below
// it, and c is shifted into the same frame. Bits of c that fall below the
// frame are OR-ed into its lowest bit. When c lies so far above the product
// that the product cannot reach the rounding position (or the product is
// zero), the frame is anchored at c and the product is one sticky bit.
module fp_fma #(
    parameter integer EXP_W = 8,
    parameter integer FRAC_W = 7,
    parameter integer LATENCY = 8
) (
    input wire clk,
    input wire rst,
    input wire s_valid,
    input wire [EXP_W+FRAC_W:0] a,
    input wire [EXP_W+FRAC_W:0] b,
    input wire [EXP_W+FRAC_W:0] c,
    output wire m_valid,
    output wire [EXP_W+FRAC_W:0] result,
    output wire [3:0] flags
);
    localparam integer OUT_W = EXP_W+FRAC_W+1;
    localparam integer SIG_W = FRAC_W+1;
    localparam integer PROD_W = 2*SIG_W;
    localparam integer SUM_W = 3*FRAC_W+8;
    localparam integer COUNT_W = $clog2(SIG_W);
    localparam integer SCALE_W = EXP_W+4+COUNT_W;
    localparam signed [SCALE_W-1:0] BIAS = (1 << (EXP_W-1)) - 1;
    localparam integer FRAC_I = FRAC_W;
    localparam signed [SCALE_W-1:0] FRAC = FRAC_I[SCALE_W-1:0];
    localparam integer NEAR_LIMIT_I = PROD_W+2;
    localparam signed [SCALE_W-1:0] NEAR_LIMIT = NEAR_LIMIT_I[SCALE_W-1:0];     // largest lsb gap of the near frame
    localparam integer NEAR_TOP_I = SUM_W-3;
    localparam signed [SCALE_W-1:0] NEAR_TOP = NEAR_TOP_I[SCALE_W-1:0];        // frame top above the product lsb
    localparam integer FAR_TOP_I = SUM_W-4;
    localparam signed [SCALE_W-1:0] FAR_TOP = FAR_TOP_I[SCALE_W-1:0];         // frame top above the lsb of c
    localparam integer ALIGN_REG = LATENCY > 1 ? 1 : 0;
    localparam integer SUM_REG = LATENCY > 2 ? 1 : 0;
    localparam integer NORM_REG = LATENCY > 3 ? 1 : 0;
    localparam integer PREP_REG = LATENCY > 4 ? 1 : 0;
    localparam integer PRODUCT_REG = LATENCY > 6 ? 2 : LATENCY > 5 ? 1 : 0;
    localparam integer SHIFT_REG = LATENCY > 7 ? 1 : 0;
    localparam integer OUTPUT_REG = LATENCY - PREP_REG - PRODUCT_REG - ALIGN_REG - SUM_REG
                                  - NORM_REG - SHIFT_REG;
    localparam [OUT_W-1:0] QNAN = {1'b0, {EXP_W{1'b1}}, 1'b1, {(FRAC_W-1){1'b0}}};

    wire sign_a, sign_b, sign_c, sign_p;
    wire [EXP_W-1:0] exp_a, exp_b, exp_c;
    wire [FRAC_W-1:0] frac_a, frac_b, frac_c;
    wire nan_a, nan_b, nan_c, inf_a, inf_b, inf_c, zero_a, zero_b, zero_c;
    wire snan, inf_p, zero_p, invalid, nan, inf, inf_sign;
    wire [SIG_W-1:0] sig_a, sig_b, sig_c;
    wire [COUNT_W-1:0] lz_a, lz_b, lz_c;
    wire signed [SCALE_W-1:0] lsb_a, lsb_b, lsb_c, lsb_p, gap, distance, exp_top;
    wire [PROD_W-1:0] product;
    wire far;
    wire prep_valid, product_valid;
    wire [SIG_W-1:0] prep_sig_a, prep_sig_b, prep_sig_c, sig_c_next;
    wire signed [SCALE_W-1:0] prep_lsb_a, prep_lsb_b, prep_lsb_c, lsb_c_next, lsb_p_next, distance_next;
    wire prep_zero_p, prep_zero_c, zero_p_next, far_next;
    wire [PROD_W-1:0] product_next;
    wire [5:0] prep_tag, tag_next;      // sign_p, sign_c, nan, invalid, inf, inf_sign
    wire [SUM_W-1:0] c_top, c_near, frame_p, frame_c;

    assign {sign_a, exp_a, frac_a} = a;
    assign {sign_b, exp_b, frac_b} = b;
    assign {sign_c, exp_c, frac_c} = c;
    assign sign_p = sign_a ^ sign_b;
    assign nan_a = (&exp_a) && (|frac_a);
    assign nan_b = (&exp_b) && (|frac_b);
    assign nan_c = (&exp_c) && (|frac_c);
    assign inf_a = (&exp_a) && !(|frac_a);
    assign inf_b = (&exp_b) && !(|frac_b);
    assign inf_c = (&exp_c) && !(|frac_c);
    assign zero_a = !(|exp_a) && !(|frac_a);
    assign zero_b = !(|exp_b) && !(|frac_b);
    assign zero_c = !(|exp_c) && !(|frac_c);
    assign snan = (nan_a && !frac_a[FRAC_W-1]) || (nan_b && !frac_b[FRAC_W-1])
               || (nan_c && !frac_c[FRAC_W-1]);
    assign inf_p = inf_a || inf_b;
    assign zero_p = zero_a || zero_b;
    assign invalid = snan || (inf_a && zero_b) || (inf_b && zero_a)
                   || (inf_p && !nan_a && !nan_b && inf_c && (sign_p != sign_c));
    assign nan = invalid || nan_a || nan_b || nan_c;
    assign inf = inf_p || inf_c;
    assign inf_sign = inf_p ? sign_p : sign_c;

    // Normalized significands and the exponent of each one's lowest bit.
    fp_normalize #(.W(SIG_W)) normalize_a (
        .value({|exp_a, frac_a}), .normalized(sig_a), .distance(lz_a)
    );
    fp_normalize #(.W(SIG_W)) normalize_b (
        .value({|exp_b, frac_b}), .normalized(sig_b), .distance(lz_b)
    );
    fp_normalize #(.W(SIG_W)) normalize_c (
        .value({|exp_c, frac_c}), .normalized(sig_c), .distance(lz_c)
    );
    assign lsb_a = $signed({{(SCALE_W-EXP_W){1'b0}}, exp_a[EXP_W-1:1], exp_a[0] || !(|exp_a)})
                 - BIAS - FRAC - $signed({{(SCALE_W-COUNT_W){1'b0}}, lz_a});
    assign lsb_b = $signed({{(SCALE_W-EXP_W){1'b0}}, exp_b[EXP_W-1:1], exp_b[0] || !(|exp_b)})
                 - BIAS - FRAC - $signed({{(SCALE_W-COUNT_W){1'b0}}, lz_b});
    assign lsb_c = $signed({{(SCALE_W-EXP_W){1'b0}}, exp_c[EXP_W-1:1], exp_c[0] || !(|exp_c)})
                 - BIAS - FRAC - $signed({{(SCALE_W-COUNT_W){1'b0}}, lz_c});
    fp_delay #(.W(3*SIG_W+3*SCALE_W+8), .LATENCY(PREP_REG)) prep_stage (
        .clk(clk), .rst(rst), .s_valid(s_valid),
        .s_data({sig_a,sig_b,sig_c,lsb_a,lsb_b,lsb_c,zero_p,zero_c,
                 sign_p,sign_c,nan,invalid,inf,inf_sign}),
        .m_valid(prep_valid),
        .m_data({prep_sig_a,prep_sig_b,prep_sig_c,prep_lsb_a,prep_lsb_b,prep_lsb_c,
                 prep_zero_p,prep_zero_c,prep_tag})
    );
    assign product = prep_sig_a * prep_sig_b;
    assign lsb_p = prep_lsb_a + prep_lsb_b;
    assign gap = prep_lsb_c - lsb_p;

    // Near frame: bit 0 weighs 2^(lsb_p - 2). c enters at the top and moves right.
    // Far frame: bit 0 weighs 2^(lsb_c - 3) and the product is below bit 0.
    assign far = prep_zero_p || (!prep_zero_c && gap > NEAR_LIMIT);
    assign distance = NEAR_LIMIT - gap;
    fp_delay #(.W(PROD_W+SIG_W+3*SCALE_W+8), .LATENCY(PRODUCT_REG)) product_stage (
        .clk(clk), .rst(rst), .s_valid(prep_valid),
        .s_data({product,prep_sig_c,prep_lsb_c,lsb_p,distance,prep_zero_p,far,prep_tag}),
        .m_valid(product_valid),
        .m_data({product_next,sig_c_next,lsb_c_next,lsb_p_next,distance_next,zero_p_next,far_next,
                 tag_next})
    );
    assign c_top = {1'b0, sig_c_next, {(SUM_W-SIG_W-1){1'b0}}};       // where the largest near gap puts c
    fp_shift_right_jam #(.W(SUM_W), .SHIFT_W(SCALE_W)) align_c (
        .value(c_top), .distance(distance_next), .shifted(c_near)
    );
    assign frame_p = far_next ? {{(SUM_W-1){1'b0}}, !zero_p_next}
                         : {{(SUM_W-PROD_W-2){1'b0}}, product_next, 2'b00};
    assign frame_c = far_next ? {{(SUM_W-SIG_W-3){1'b0}}, sig_c_next, 3'b000} : c_near;
    assign exp_top = far_next ? lsb_c_next + FAR_TOP : lsb_p_next + NEAR_TOP;

    wire align_valid, sum_valid, pack_valid;
    wire nan_pack, invalid_pack, inf_pack, inf_sign_pack;
    wire [SUM_W-1:0] p_next, c_next, sum, sum_next;
    wire signed [SCALE_W-1:0] exp_align, exp_sum;
    wire sign_p_align, sign_c_align, nan_align, invalid_align, inf_align, inf_sign_align;
    wire p_is_big, sum_sign, sign_sum, nan_sum, invalid_sum, inf_sum, inf_sign_sum;
    wire [OUT_W-1:0] finite_result, selected;
    wire [3:0] finite_flags, selected_flags;

    fp_delay #(.W(2*SUM_W+SCALE_W+6), .LATENCY(ALIGN_REG)) align_stage (
        .clk(clk), .rst(rst), .s_valid(product_valid),
        .s_data({frame_p,frame_c,exp_top,tag_next}),
        .m_valid(align_valid),
        .m_data({p_next,c_next,exp_align,sign_p_align,sign_c_align,nan_align,
                 invalid_align,inf_align,inf_sign_align})
    );
    assign p_is_big = p_next >= c_next;
    assign sum = (sign_p_align == sign_c_align) ? p_next + c_next
               : p_is_big ? p_next - c_next : c_next - p_next;
    // Exact cancellation gives positive zero. Two zeros of one sign keep it.
    assign sum_sign = (sign_p_align == sign_c_align) ? sign_p_align
                    : (p_next == c_next) ? 1'b0
                    : p_is_big ? sign_p_align : sign_c_align;
    fp_delay #(.W(SUM_W+SCALE_W+5), .LATENCY(SUM_REG)) sum_stage (
        .clk(clk), .rst(rst), .s_valid(align_valid),
        .s_data({sum,exp_align,sum_sign,nan_align,invalid_align,inf_align,inf_sign_align}),
        .m_valid(sum_valid),
        .m_data({sum_next,exp_sum,sign_sum,nan_sum,invalid_sum,inf_sum,inf_sign_sum})
    );

    fp_round #(
        .EXP_W(EXP_W), .FRAC_W(FRAC_W), .IN_W(SUM_W), .SCALE_W(SCALE_W),
        .TAG_W(4), .NORM_REG(NORM_REG), .SHIFT_REG(SHIFT_REG)
    ) pack (
        .clk(clk), .rst(rst), .s_valid(sum_valid),
        .s_tag({nan_sum,invalid_sum,inf_sum,inf_sign_sum}), .m_valid(pack_valid),
        .m_tag({nan_pack,invalid_pack,inf_pack,inf_sign_pack}),
        .sign(sign_sum), .magnitude(sum_next), .exp_top(exp_sum),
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
