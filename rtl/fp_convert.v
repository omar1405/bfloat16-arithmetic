// Convert binary floats with a common exponent format.
// Defaults implement FP32 -> BF16. Set IN_FRAC_W=7, OUT_FRAC_W=23 for the inverse.
module fp_convert #(
    parameter integer EXP_W = 8,
    parameter integer IN_FRAC_W = 23,
    parameter integer OUT_FRAC_W = 7,
    parameter integer LATENCY = 1
) (
    input wire clk,
    input wire rst,
    input wire s_valid,
    input wire [EXP_W+IN_FRAC_W:0] a,
    output wire m_valid,
    output wire [EXP_W+OUT_FRAC_W:0] result,
    output wire [3:0] flags
);
    localparam integer OUT_W = EXP_W+OUT_FRAC_W+1;
    localparam integer DROP = IN_FRAC_W-OUT_FRAC_W;
    localparam [OUT_W-1:0] QNAN = {1'b0, {EXP_W{1'b1}}, 1'b1, {(OUT_FRAC_W-1){1'b0}}};

    wire sign, exp_ones, nan, inf, invalid;
    wire [EXP_W-1:0] exp_bits;
    wire [IN_FRAC_W-1:0] frac;
    wire [OUT_W-2:0] highest_bits, rounded_bits;
    wire guard, sticky, inexact, increment, overflow, underflow;
    wire [OUT_W-1:0] selected;
    wire [3:0] selected_flags;

    assign {sign, exp_bits, frac} = a;
    assign exp_ones = &exp_bits;
    assign nan = exp_ones && (|frac);
    assign inf = exp_ones && !(|frac);
    assign invalid = nan && !frac[IN_FRAC_W-1];

    // With a common exponent width, the encoded magnitude can be rounded
    // as an integer. A fraction carry increments the encoded exponent.
    generate
        if (DROP > 0) begin : narrow
            assign highest_bits = {exp_bits, frac[IN_FRAC_W-1:DROP]};
            assign guard = frac[DROP-1];
        end else begin : widen
            assign highest_bits = {exp_bits, frac, {(-DROP){1'b0}}};
            assign guard = 1'b0;
        end
        if (DROP > 1) begin : sticky_bits
            assign sticky = |frac[DROP-2:0];
        end else begin : no_sticky_bits
            assign sticky = 1'b0;
        end
    endgenerate
    assign increment = guard && (sticky || highest_bits[0]);
    assign rounded_bits = highest_bits + {{(OUT_W-2){1'b0}}, increment};
    assign inexact = guard || sticky;
    assign overflow = &rounded_bits[OUT_FRAC_W +: EXP_W];
    assign underflow = !(|rounded_bits[OUT_FRAC_W +: EXP_W]) && inexact;

    assign selected = nan ? QNAN
                    : inf ? {sign, {EXP_W{1'b1}}, {OUT_FRAC_W{1'b0}}}
                    : {sign, rounded_bits};
    assign selected_flags = nan ? {invalid, 3'b000}
                          : inf ? 4'b0000 : {1'b0, overflow, underflow, inexact};
    fp_delay #(.W(OUT_W+4), .LATENCY(LATENCY)) output_stage (
        .clk(clk), .rst(rst), .s_valid(s_valid),
        .s_data({selected,selected_flags}), .m_valid(m_valid), .m_data({result,flags})
    );
endmodule
