// Convert a signed two's-complement integer of INT_W bits to a binary float,
// rounding to nearest, ties to even. Zero converts to positive zero.
module fp_from_int #(
    parameter integer EXP_W = 8,
    parameter integer FRAC_W = 7,
    parameter integer INT_W = 16,
    parameter integer LATENCY = 1
) (
    input wire clk,
    input wire rst,
    input wire s_valid,
    input wire [INT_W-1:0] a,
    output wire m_valid,
    output wire [EXP_W+FRAC_W:0] result,
    output wire [3:0] flags
);
    localparam integer OUT_W = EXP_W+FRAC_W+1;
    localparam integer ROUND_W = FRAC_W+4;
    localparam integer NORM_W = INT_W < ROUND_W ? ROUND_W : INT_W;
    localparam integer INT_SCALE_W = $clog2(NORM_W)+2;
    localparam integer SCALE_W = EXP_W+3 > INT_SCALE_W ? EXP_W+3 : INT_SCALE_W;
    localparam integer TOP_I = INT_W-1;
    localparam signed [SCALE_W-1:0] TOP = TOP_I[SCALE_W-1:0];

    wire negative, pack_valid, unused_tag;
    wire [INT_W-1:0] magnitude;
    wire [OUT_W-1:0] rounded;
    wire [3:0] rounded_flags;

    assign negative = a[INT_W-1];
    // The most negative integer is its own two's complement, which is its
    // magnitude as an unsigned number.
    assign magnitude = negative ? ~a + {{(INT_W-1){1'b0}}, 1'b1} : a;
    fp_round #(.EXP_W(EXP_W), .FRAC_W(FRAC_W), .IN_W(INT_W), .SCALE_W(SCALE_W)) pack (
        .clk(clk), .rst(rst), .s_valid(s_valid), .s_tag(1'b0),
        .m_valid(pack_valid), .m_tag(unused_tag),
        .sign(negative), .magnitude(magnitude), .exp_top(TOP),
        .result(rounded), .flags(rounded_flags)
    );
    fp_delay #(.W(OUT_W+4), .LATENCY(LATENCY)) output_stage (
        .clk(clk), .rst(rst), .s_valid(pack_valid),
        .s_data({rounded,rounded_flags}), .m_valid(m_valid), .m_data({result,flags})
    );
endmodule
