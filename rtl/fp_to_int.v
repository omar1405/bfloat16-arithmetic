// Convert a binary float to a signed two's-complement integer of INT_W bits.
// Rounds to nearest, ties to even, or toward zero when TOWARD_ZERO is not 0.
// A NaN, an infinity or a value out of range raises invalid and returns the
// nearest limit; a NaN returns the largest integer. Otherwise the only flag
// is inexact.
module fp_to_int #(
    parameter integer EXP_W = 8,
    parameter integer FRAC_W = 7,
    parameter integer INT_W = 16,
    parameter integer TOWARD_ZERO = 0,
    parameter integer LATENCY = 1
) (
    input wire clk,
    input wire rst,
    input wire s_valid,
    input wire [EXP_W+FRAC_W:0] a,
    output wire m_valid,
    output wire [INT_W-1:0] result,
    output wire [3:0] flags
);
    // Fixed-point word: integer bits, then a guard bit and a sticky bit.
    localparam integer SIG_W = FRAC_W+1;
    localparam integer T = (INT_W > SIG_W ? INT_W : SIG_W) + 2;
    localparam integer T_SCALE_W = $clog2(T)+3;
    localparam integer SCALE_W = EXP_W+3 > T_SCALE_W ? EXP_W+3 : T_SCALE_W;
    localparam signed [SCALE_W-1:0] BIAS = (1 << (EXP_W-1)) - 1;
    localparam integer TOP_I = T-3;
    localparam signed [SCALE_W-1:0] TOP = TOP_I[SCALE_W-1:0];      // exponent of the word's top bit
    localparam [INT_W-1:0] LARGEST = {1'b0, {(INT_W-1){1'b1}}};
    localparam [INT_W-1:0] SMALLEST = {1'b1, {(INT_W-1){1'b0}}};

    wire sign, exp_zero, exp_ones, nan, inf;
    wire [EXP_W-1:0] exp_bits, eff;
    wire [FRAC_W-1:0] frac;
    wire [T-1:0] placed, shifted;
    wire signed [SCALE_W-1:0] exponent, distance;
    wire above, guard, sticky, increment, too_big, invalid;
    wire [T-2:0] rounded;
    wire [INT_W-1:0] low, value;

    assign {sign, exp_bits, frac} = a;
    assign exp_zero = !(|exp_bits);
    assign exp_ones = &exp_bits;
    assign nan = exp_ones && (|frac);
    assign inf = exp_ones && !(|frac);
    assign eff = exp_zero ? {{(EXP_W-1){1'b0}}, 1'b1} : exp_bits;
    assign exponent = $signed({{(SCALE_W-EXP_W){1'b0}}, eff}) - BIAS;

    // The significand starts at the top of the word, where its leading bit
    // weighs 2^TOP, and moves right to its own exponent.
    assign placed = {!exp_zero, frac, {(T-SIG_W){1'b0}}};
    assign distance = TOP - exponent;
    assign above = distance[SCALE_W-1];             // exponent above TOP: out of range
    fp_shift_right_jam #(.W(T), .SHIFT_W(SCALE_W)) align (
        .value(placed), .distance(distance), .shifted(shifted)
    );
    assign guard = shifted[1];
    assign sticky = shifted[0];
    assign increment = (TOWARD_ZERO == 0) && guard && (sticky || shifted[2]);
    assign rounded = {1'b0, shifted[T-1:2]} + {{(T-2){1'b0}}, increment};

    // In range: up to 2^(INT_W-1)-1, or 2^(INT_W-1) for a negative value.
    assign low = rounded[INT_W-1:0];
    generate
        if (T-1 > INT_W) begin : wide_check
            assign too_big = above || (|rounded[T-2:INT_W])
                           || (rounded[INT_W-1] && (!sign || (|rounded[INT_W-2:0])));
        end else begin : exact_check
            assign too_big = above
                           || (rounded[INT_W-1] && (!sign || (|rounded[INT_W-2:0])));
        end
    endgenerate
    assign invalid = nan || inf || too_big;
    assign value = sign ? ~low + {{(INT_W-1){1'b0}}, 1'b1} : low;

    fp_delay #(.W(INT_W+4), .LATENCY(LATENCY)) output_stage (
        .clk(clk), .rst(rst), .s_valid(s_valid),
        .s_data({invalid ? ((nan || !sign) ? LARGEST : SMALLEST) : value,
                 invalid, 2'b00, !invalid && (guard || sticky)}),
        .m_valid(m_valid), .m_data({result,flags})
    );
endmodule
