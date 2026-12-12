// Multiply two values and round to the same binary floating-point format.
module fp_mul #(
    parameter integer EXP_W = 8,
    parameter integer FRAC_W = 7,
    parameter integer LATENCY = 1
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
    fp_mul_widen #(
        .EXP_W(EXP_W), .FRAC_W(FRAC_W), .OUT_FRAC_W(FRAC_W), .LATENCY(LATENCY)
    ) same_format (
        .clk(clk), .rst(rst), .s_valid(s_valid), .a(a), .b(b),
        .m_valid(m_valid), .result(result), .flags(flags)
    );
endmodule
