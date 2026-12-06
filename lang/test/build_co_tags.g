-- expect: ok
-- run: co_tags: 32895
-- A coroutine's tag past a byte (lang/crt.c, struct g_co): main and 255
-- roots spawn coro starts are 256 tags, and the scheduler's switch and g_co_new
-- take the last as they take the first. Each root returns its argument
-- plus its number, awaited before the next starts, so that one slot of
-- the table serves them all.
fn r1 n int -> int = n + 1
fn r2 n int -> int = n + 2
fn r3 n int -> int = n + 3
fn r4 n int -> int = n + 4
fn r5 n int -> int = n + 5
fn r6 n int -> int = n + 6
fn r7 n int -> int = n + 7
fn r8 n int -> int = n + 8
fn r9 n int -> int = n + 9
fn r10 n int -> int = n + 10
fn r11 n int -> int = n + 11
fn r12 n int -> int = n + 12
fn r13 n int -> int = n + 13
fn r14 n int -> int = n + 14
fn r15 n int -> int = n + 15
fn r16 n int -> int = n + 16
fn r17 n int -> int = n + 17
fn r18 n int -> int = n + 18
fn r19 n int -> int = n + 19
fn r20 n int -> int = n + 20
fn r21 n int -> int = n + 21
fn r22 n int -> int = n + 22
fn r23 n int -> int = n + 23
fn r24 n int -> int = n + 24
fn r25 n int -> int = n + 25
fn r26 n int -> int = n + 26
fn r27 n int -> int = n + 27
fn r28 n int -> int = n + 28
fn r29 n int -> int = n + 29
fn r30 n int -> int = n + 30
fn r31 n int -> int = n + 31
fn r32 n int -> int = n + 32
fn r33 n int -> int = n + 33
fn r34 n int -> int = n + 34
fn r35 n int -> int = n + 35
fn r36 n int -> int = n + 36
fn r37 n int -> int = n + 37
fn r38 n int -> int = n + 38
fn r39 n int -> int = n + 39
fn r40 n int -> int = n + 40
fn r41 n int -> int = n + 41
fn r42 n int -> int = n + 42
fn r43 n int -> int = n + 43
fn r44 n int -> int = n + 44
fn r45 n int -> int = n + 45
fn r46 n int -> int = n + 46
fn r47 n int -> int = n + 47
fn r48 n int -> int = n + 48
fn r49 n int -> int = n + 49
fn r50 n int -> int = n + 50
fn r51 n int -> int = n + 51
fn r52 n int -> int = n + 52
fn r53 n int -> int = n + 53
fn r54 n int -> int = n + 54
fn r55 n int -> int = n + 55
fn r56 n int -> int = n + 56
fn r57 n int -> int = n + 57
fn r58 n int -> int = n + 58
fn r59 n int -> int = n + 59
fn r60 n int -> int = n + 60
fn r61 n int -> int = n + 61
fn r62 n int -> int = n + 62
fn r63 n int -> int = n + 63
fn r64 n int -> int = n + 64
fn r65 n int -> int = n + 65
fn r66 n int -> int = n + 66
fn r67 n int -> int = n + 67
fn r68 n int -> int = n + 68
fn r69 n int -> int = n + 69
fn r70 n int -> int = n + 70
fn r71 n int -> int = n + 71
fn r72 n int -> int = n + 72
fn r73 n int -> int = n + 73
fn r74 n int -> int = n + 74
fn r75 n int -> int = n + 75
fn r76 n int -> int = n + 76
fn r77 n int -> int = n + 77
fn r78 n int -> int = n + 78
fn r79 n int -> int = n + 79
fn r80 n int -> int = n + 80
fn r81 n int -> int = n + 81
fn r82 n int -> int = n + 82
fn r83 n int -> int = n + 83
fn r84 n int -> int = n + 84
fn r85 n int -> int = n + 85
fn r86 n int -> int = n + 86
fn r87 n int -> int = n + 87
fn r88 n int -> int = n + 88
fn r89 n int -> int = n + 89
fn r90 n int -> int = n + 90
fn r91 n int -> int = n + 91
fn r92 n int -> int = n + 92
fn r93 n int -> int = n + 93
fn r94 n int -> int = n + 94
fn r95 n int -> int = n + 95
fn r96 n int -> int = n + 96
fn r97 n int -> int = n + 97
fn r98 n int -> int = n + 98
fn r99 n int -> int = n + 99
fn r100 n int -> int = n + 100
fn r101 n int -> int = n + 101
fn r102 n int -> int = n + 102
fn r103 n int -> int = n + 103
fn r104 n int -> int = n + 104
fn r105 n int -> int = n + 105
fn r106 n int -> int = n + 106
fn r107 n int -> int = n + 107
fn r108 n int -> int = n + 108
fn r109 n int -> int = n + 109
fn r110 n int -> int = n + 110
fn r111 n int -> int = n + 111
fn r112 n int -> int = n + 112
fn r113 n int -> int = n + 113
fn r114 n int -> int = n + 114
fn r115 n int -> int = n + 115
fn r116 n int -> int = n + 116
fn r117 n int -> int = n + 117
fn r118 n int -> int = n + 118
fn r119 n int -> int = n + 119
fn r120 n int -> int = n + 120
fn r121 n int -> int = n + 121
fn r122 n int -> int = n + 122
fn r123 n int -> int = n + 123
fn r124 n int -> int = n + 124
fn r125 n int -> int = n + 125
fn r126 n int -> int = n + 126
fn r127 n int -> int = n + 127
fn r128 n int -> int = n + 128
fn r129 n int -> int = n + 129
fn r130 n int -> int = n + 130
fn r131 n int -> int = n + 131
fn r132 n int -> int = n + 132
fn r133 n int -> int = n + 133
fn r134 n int -> int = n + 134
fn r135 n int -> int = n + 135
fn r136 n int -> int = n + 136
fn r137 n int -> int = n + 137
fn r138 n int -> int = n + 138
fn r139 n int -> int = n + 139
fn r140 n int -> int = n + 140
fn r141 n int -> int = n + 141
fn r142 n int -> int = n + 142
fn r143 n int -> int = n + 143
fn r144 n int -> int = n + 144
fn r145 n int -> int = n + 145
fn r146 n int -> int = n + 146
fn r147 n int -> int = n + 147
fn r148 n int -> int = n + 148
fn r149 n int -> int = n + 149
fn r150 n int -> int = n + 150
fn r151 n int -> int = n + 151
fn r152 n int -> int = n + 152
fn r153 n int -> int = n + 153
fn r154 n int -> int = n + 154
fn r155 n int -> int = n + 155
fn r156 n int -> int = n + 156
fn r157 n int -> int = n + 157
fn r158 n int -> int = n + 158
fn r159 n int -> int = n + 159
fn r160 n int -> int = n + 160
fn r161 n int -> int = n + 161
fn r162 n int -> int = n + 162
fn r163 n int -> int = n + 163
fn r164 n int -> int = n + 164
fn r165 n int -> int = n + 165
fn r166 n int -> int = n + 166
fn r167 n int -> int = n + 167
fn r168 n int -> int = n + 168
fn r169 n int -> int = n + 169
fn r170 n int -> int = n + 170
fn r171 n int -> int = n + 171
fn r172 n int -> int = n + 172
fn r173 n int -> int = n + 173
fn r174 n int -> int = n + 174
fn r175 n int -> int = n + 175
fn r176 n int -> int = n + 176
fn r177 n int -> int = n + 177
fn r178 n int -> int = n + 178
fn r179 n int -> int = n + 179
fn r180 n int -> int = n + 180
fn r181 n int -> int = n + 181
fn r182 n int -> int = n + 182
fn r183 n int -> int = n + 183
fn r184 n int -> int = n + 184
fn r185 n int -> int = n + 185
fn r186 n int -> int = n + 186
fn r187 n int -> int = n + 187
fn r188 n int -> int = n + 188
fn r189 n int -> int = n + 189
fn r190 n int -> int = n + 190
fn r191 n int -> int = n + 191
fn r192 n int -> int = n + 192
fn r193 n int -> int = n + 193
fn r194 n int -> int = n + 194
fn r195 n int -> int = n + 195
fn r196 n int -> int = n + 196
fn r197 n int -> int = n + 197
fn r198 n int -> int = n + 198
fn r199 n int -> int = n + 199
fn r200 n int -> int = n + 200
fn r201 n int -> int = n + 201
fn r202 n int -> int = n + 202
fn r203 n int -> int = n + 203
fn r204 n int -> int = n + 204
fn r205 n int -> int = n + 205
fn r206 n int -> int = n + 206
fn r207 n int -> int = n + 207
fn r208 n int -> int = n + 208
fn r209 n int -> int = n + 209
fn r210 n int -> int = n + 210
fn r211 n int -> int = n + 211
fn r212 n int -> int = n + 212
fn r213 n int -> int = n + 213
fn r214 n int -> int = n + 214
fn r215 n int -> int = n + 215
fn r216 n int -> int = n + 216
fn r217 n int -> int = n + 217
fn r218 n int -> int = n + 218
fn r219 n int -> int = n + 219
fn r220 n int -> int = n + 220
fn r221 n int -> int = n + 221
fn r222 n int -> int = n + 222
fn r223 n int -> int = n + 223
fn r224 n int -> int = n + 224
fn r225 n int -> int = n + 225
fn r226 n int -> int = n + 226
fn r227 n int -> int = n + 227
fn r228 n int -> int = n + 228
fn r229 n int -> int = n + 229
fn r230 n int -> int = n + 230
fn r231 n int -> int = n + 231
fn r232 n int -> int = n + 232
fn r233 n int -> int = n + 233
fn r234 n int -> int = n + 234
fn r235 n int -> int = n + 235
fn r236 n int -> int = n + 236
fn r237 n int -> int = n + 237
fn r238 n int -> int = n + 238
fn r239 n int -> int = n + 239
fn r240 n int -> int = n + 240
fn r241 n int -> int = n + 241
fn r242 n int -> int = n + 242
fn r243 n int -> int = n + 243
fn r244 n int -> int = n + 244
fn r245 n int -> int = n + 245
fn r246 n int -> int = n + 246
fn r247 n int -> int = n + 247
fn r248 n int -> int = n + 248
fn r249 n int -> int = n + 249
fn r250 n int -> int = n + 250
fn r251 n int -> int = n + 251
fn r252 n int -> int = n + 252
fn r253 n int -> int = n + 253
fn r254 n int -> int = n + 254
fn r255 n int -> int = n + 255
fn main = {
  var s = 0
  { let t = spawn coro r1 1; s = s + try await t }
  { let t = spawn coro r2 1; s = s + try await t }
  { let t = spawn coro r3 1; s = s + try await t }
  { let t = spawn coro r4 1; s = s + try await t }
  { let t = spawn coro r5 1; s = s + try await t }
  { let t = spawn coro r6 1; s = s + try await t }
  { let t = spawn coro r7 1; s = s + try await t }
  { let t = spawn coro r8 1; s = s + try await t }
  { let t = spawn coro r9 1; s = s + try await t }
  { let t = spawn coro r10 1; s = s + try await t }
  { let t = spawn coro r11 1; s = s + try await t }
  { let t = spawn coro r12 1; s = s + try await t }
  { let t = spawn coro r13 1; s = s + try await t }
  { let t = spawn coro r14 1; s = s + try await t }
  { let t = spawn coro r15 1; s = s + try await t }
  { let t = spawn coro r16 1; s = s + try await t }
  { let t = spawn coro r17 1; s = s + try await t }
  { let t = spawn coro r18 1; s = s + try await t }
  { let t = spawn coro r19 1; s = s + try await t }
  { let t = spawn coro r20 1; s = s + try await t }
  { let t = spawn coro r21 1; s = s + try await t }
  { let t = spawn coro r22 1; s = s + try await t }
  { let t = spawn coro r23 1; s = s + try await t }
  { let t = spawn coro r24 1; s = s + try await t }
  { let t = spawn coro r25 1; s = s + try await t }
  { let t = spawn coro r26 1; s = s + try await t }
  { let t = spawn coro r27 1; s = s + try await t }
  { let t = spawn coro r28 1; s = s + try await t }
  { let t = spawn coro r29 1; s = s + try await t }
  { let t = spawn coro r30 1; s = s + try await t }
  { let t = spawn coro r31 1; s = s + try await t }
  { let t = spawn coro r32 1; s = s + try await t }
  { let t = spawn coro r33 1; s = s + try await t }
  { let t = spawn coro r34 1; s = s + try await t }
  { let t = spawn coro r35 1; s = s + try await t }
  { let t = spawn coro r36 1; s = s + try await t }
  { let t = spawn coro r37 1; s = s + try await t }
  { let t = spawn coro r38 1; s = s + try await t }
  { let t = spawn coro r39 1; s = s + try await t }
  { let t = spawn coro r40 1; s = s + try await t }
  { let t = spawn coro r41 1; s = s + try await t }
  { let t = spawn coro r42 1; s = s + try await t }
  { let t = spawn coro r43 1; s = s + try await t }
  { let t = spawn coro r44 1; s = s + try await t }
  { let t = spawn coro r45 1; s = s + try await t }
  { let t = spawn coro r46 1; s = s + try await t }
  { let t = spawn coro r47 1; s = s + try await t }
  { let t = spawn coro r48 1; s = s + try await t }
  { let t = spawn coro r49 1; s = s + try await t }
  { let t = spawn coro r50 1; s = s + try await t }
  { let t = spawn coro r51 1; s = s + try await t }
  { let t = spawn coro r52 1; s = s + try await t }
  { let t = spawn coro r53 1; s = s + try await t }
  { let t = spawn coro r54 1; s = s + try await t }
  { let t = spawn coro r55 1; s = s + try await t }
  { let t = spawn coro r56 1; s = s + try await t }
  { let t = spawn coro r57 1; s = s + try await t }
  { let t = spawn coro r58 1; s = s + try await t }
  { let t = spawn coro r59 1; s = s + try await t }
  { let t = spawn coro r60 1; s = s + try await t }
  { let t = spawn coro r61 1; s = s + try await t }
  { let t = spawn coro r62 1; s = s + try await t }
  { let t = spawn coro r63 1; s = s + try await t }
  { let t = spawn coro r64 1; s = s + try await t }
  { let t = spawn coro r65 1; s = s + try await t }
  { let t = spawn coro r66 1; s = s + try await t }
  { let t = spawn coro r67 1; s = s + try await t }
  { let t = spawn coro r68 1; s = s + try await t }
  { let t = spawn coro r69 1; s = s + try await t }
  { let t = spawn coro r70 1; s = s + try await t }
  { let t = spawn coro r71 1; s = s + try await t }
  { let t = spawn coro r72 1; s = s + try await t }
  { let t = spawn coro r73 1; s = s + try await t }
  { let t = spawn coro r74 1; s = s + try await t }
  { let t = spawn coro r75 1; s = s + try await t }
  { let t = spawn coro r76 1; s = s + try await t }
  { let t = spawn coro r77 1; s = s + try await t }
  { let t = spawn coro r78 1; s = s + try await t }
  { let t = spawn coro r79 1; s = s + try await t }
  { let t = spawn coro r80 1; s = s + try await t }
  { let t = spawn coro r81 1; s = s + try await t }
  { let t = spawn coro r82 1; s = s + try await t }
  { let t = spawn coro r83 1; s = s + try await t }
  { let t = spawn coro r84 1; s = s + try await t }
  { let t = spawn coro r85 1; s = s + try await t }
  { let t = spawn coro r86 1; s = s + try await t }
  { let t = spawn coro r87 1; s = s + try await t }
  { let t = spawn coro r88 1; s = s + try await t }
  { let t = spawn coro r89 1; s = s + try await t }
  { let t = spawn coro r90 1; s = s + try await t }
  { let t = spawn coro r91 1; s = s + try await t }
  { let t = spawn coro r92 1; s = s + try await t }
  { let t = spawn coro r93 1; s = s + try await t }
  { let t = spawn coro r94 1; s = s + try await t }
  { let t = spawn coro r95 1; s = s + try await t }
  { let t = spawn coro r96 1; s = s + try await t }
  { let t = spawn coro r97 1; s = s + try await t }
  { let t = spawn coro r98 1; s = s + try await t }
  { let t = spawn coro r99 1; s = s + try await t }
  { let t = spawn coro r100 1; s = s + try await t }
  { let t = spawn coro r101 1; s = s + try await t }
  { let t = spawn coro r102 1; s = s + try await t }
  { let t = spawn coro r103 1; s = s + try await t }
  { let t = spawn coro r104 1; s = s + try await t }
  { let t = spawn coro r105 1; s = s + try await t }
  { let t = spawn coro r106 1; s = s + try await t }
  { let t = spawn coro r107 1; s = s + try await t }
  { let t = spawn coro r108 1; s = s + try await t }
  { let t = spawn coro r109 1; s = s + try await t }
  { let t = spawn coro r110 1; s = s + try await t }
  { let t = spawn coro r111 1; s = s + try await t }
  { let t = spawn coro r112 1; s = s + try await t }
  { let t = spawn coro r113 1; s = s + try await t }
  { let t = spawn coro r114 1; s = s + try await t }
  { let t = spawn coro r115 1; s = s + try await t }
  { let t = spawn coro r116 1; s = s + try await t }
  { let t = spawn coro r117 1; s = s + try await t }
  { let t = spawn coro r118 1; s = s + try await t }
  { let t = spawn coro r119 1; s = s + try await t }
  { let t = spawn coro r120 1; s = s + try await t }
  { let t = spawn coro r121 1; s = s + try await t }
  { let t = spawn coro r122 1; s = s + try await t }
  { let t = spawn coro r123 1; s = s + try await t }
  { let t = spawn coro r124 1; s = s + try await t }
  { let t = spawn coro r125 1; s = s + try await t }
  { let t = spawn coro r126 1; s = s + try await t }
  { let t = spawn coro r127 1; s = s + try await t }
  { let t = spawn coro r128 1; s = s + try await t }
  { let t = spawn coro r129 1; s = s + try await t }
  { let t = spawn coro r130 1; s = s + try await t }
  { let t = spawn coro r131 1; s = s + try await t }
  { let t = spawn coro r132 1; s = s + try await t }
  { let t = spawn coro r133 1; s = s + try await t }
  { let t = spawn coro r134 1; s = s + try await t }
  { let t = spawn coro r135 1; s = s + try await t }
  { let t = spawn coro r136 1; s = s + try await t }
  { let t = spawn coro r137 1; s = s + try await t }
  { let t = spawn coro r138 1; s = s + try await t }
  { let t = spawn coro r139 1; s = s + try await t }
  { let t = spawn coro r140 1; s = s + try await t }
  { let t = spawn coro r141 1; s = s + try await t }
  { let t = spawn coro r142 1; s = s + try await t }
  { let t = spawn coro r143 1; s = s + try await t }
  { let t = spawn coro r144 1; s = s + try await t }
  { let t = spawn coro r145 1; s = s + try await t }
  { let t = spawn coro r146 1; s = s + try await t }
  { let t = spawn coro r147 1; s = s + try await t }
  { let t = spawn coro r148 1; s = s + try await t }
  { let t = spawn coro r149 1; s = s + try await t }
  { let t = spawn coro r150 1; s = s + try await t }
  { let t = spawn coro r151 1; s = s + try await t }
  { let t = spawn coro r152 1; s = s + try await t }
  { let t = spawn coro r153 1; s = s + try await t }
  { let t = spawn coro r154 1; s = s + try await t }
  { let t = spawn coro r155 1; s = s + try await t }
  { let t = spawn coro r156 1; s = s + try await t }
  { let t = spawn coro r157 1; s = s + try await t }
  { let t = spawn coro r158 1; s = s + try await t }
  { let t = spawn coro r159 1; s = s + try await t }
  { let t = spawn coro r160 1; s = s + try await t }
  { let t = spawn coro r161 1; s = s + try await t }
  { let t = spawn coro r162 1; s = s + try await t }
  { let t = spawn coro r163 1; s = s + try await t }
  { let t = spawn coro r164 1; s = s + try await t }
  { let t = spawn coro r165 1; s = s + try await t }
  { let t = spawn coro r166 1; s = s + try await t }
  { let t = spawn coro r167 1; s = s + try await t }
  { let t = spawn coro r168 1; s = s + try await t }
  { let t = spawn coro r169 1; s = s + try await t }
  { let t = spawn coro r170 1; s = s + try await t }
  { let t = spawn coro r171 1; s = s + try await t }
  { let t = spawn coro r172 1; s = s + try await t }
  { let t = spawn coro r173 1; s = s + try await t }
  { let t = spawn coro r174 1; s = s + try await t }
  { let t = spawn coro r175 1; s = s + try await t }
  { let t = spawn coro r176 1; s = s + try await t }
  { let t = spawn coro r177 1; s = s + try await t }
  { let t = spawn coro r178 1; s = s + try await t }
  { let t = spawn coro r179 1; s = s + try await t }
  { let t = spawn coro r180 1; s = s + try await t }
  { let t = spawn coro r181 1; s = s + try await t }
  { let t = spawn coro r182 1; s = s + try await t }
  { let t = spawn coro r183 1; s = s + try await t }
  { let t = spawn coro r184 1; s = s + try await t }
  { let t = spawn coro r185 1; s = s + try await t }
  { let t = spawn coro r186 1; s = s + try await t }
  { let t = spawn coro r187 1; s = s + try await t }
  { let t = spawn coro r188 1; s = s + try await t }
  { let t = spawn coro r189 1; s = s + try await t }
  { let t = spawn coro r190 1; s = s + try await t }
  { let t = spawn coro r191 1; s = s + try await t }
  { let t = spawn coro r192 1; s = s + try await t }
  { let t = spawn coro r193 1; s = s + try await t }
  { let t = spawn coro r194 1; s = s + try await t }
  { let t = spawn coro r195 1; s = s + try await t }
  { let t = spawn coro r196 1; s = s + try await t }
  { let t = spawn coro r197 1; s = s + try await t }
  { let t = spawn coro r198 1; s = s + try await t }
  { let t = spawn coro r199 1; s = s + try await t }
  { let t = spawn coro r200 1; s = s + try await t }
  { let t = spawn coro r201 1; s = s + try await t }
  { let t = spawn coro r202 1; s = s + try await t }
  { let t = spawn coro r203 1; s = s + try await t }
  { let t = spawn coro r204 1; s = s + try await t }
  { let t = spawn coro r205 1; s = s + try await t }
  { let t = spawn coro r206 1; s = s + try await t }
  { let t = spawn coro r207 1; s = s + try await t }
  { let t = spawn coro r208 1; s = s + try await t }
  { let t = spawn coro r209 1; s = s + try await t }
  { let t = spawn coro r210 1; s = s + try await t }
  { let t = spawn coro r211 1; s = s + try await t }
  { let t = spawn coro r212 1; s = s + try await t }
  { let t = spawn coro r213 1; s = s + try await t }
  { let t = spawn coro r214 1; s = s + try await t }
  { let t = spawn coro r215 1; s = s + try await t }
  { let t = spawn coro r216 1; s = s + try await t }
  { let t = spawn coro r217 1; s = s + try await t }
  { let t = spawn coro r218 1; s = s + try await t }
  { let t = spawn coro r219 1; s = s + try await t }
  { let t = spawn coro r220 1; s = s + try await t }
  { let t = spawn coro r221 1; s = s + try await t }
  { let t = spawn coro r222 1; s = s + try await t }
  { let t = spawn coro r223 1; s = s + try await t }
  { let t = spawn coro r224 1; s = s + try await t }
  { let t = spawn coro r225 1; s = s + try await t }
  { let t = spawn coro r226 1; s = s + try await t }
  { let t = spawn coro r227 1; s = s + try await t }
  { let t = spawn coro r228 1; s = s + try await t }
  { let t = spawn coro r229 1; s = s + try await t }
  { let t = spawn coro r230 1; s = s + try await t }
  { let t = spawn coro r231 1; s = s + try await t }
  { let t = spawn coro r232 1; s = s + try await t }
  { let t = spawn coro r233 1; s = s + try await t }
  { let t = spawn coro r234 1; s = s + try await t }
  { let t = spawn coro r235 1; s = s + try await t }
  { let t = spawn coro r236 1; s = s + try await t }
  { let t = spawn coro r237 1; s = s + try await t }
  { let t = spawn coro r238 1; s = s + try await t }
  { let t = spawn coro r239 1; s = s + try await t }
  { let t = spawn coro r240 1; s = s + try await t }
  { let t = spawn coro r241 1; s = s + try await t }
  { let t = spawn coro r242 1; s = s + try await t }
  { let t = spawn coro r243 1; s = s + try await t }
  { let t = spawn coro r244 1; s = s + try await t }
  { let t = spawn coro r245 1; s = s + try await t }
  { let t = spawn coro r246 1; s = s + try await t }
  { let t = spawn coro r247 1; s = s + try await t }
  { let t = spawn coro r248 1; s = s + try await t }
  { let t = spawn coro r249 1; s = s + try await t }
  { let t = spawn coro r250 1; s = s + try await t }
  { let t = spawn coro r251 1; s = s + try await t }
  { let t = spawn coro r252 1; s = s + try await t }
  { let t = spawn coro r253 1; s = s + try await t }
  { let t = spawn coro r254 1; s = s + try await t }
  { let t = spawn coro r255 1; s = s + try await t }
  print "co_tags: " s "\n"
  exit 0
}
