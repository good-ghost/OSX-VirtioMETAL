# 변환기 시험 fixture

`<커널>.<source|metallib>.bc`는 우리 Metal 장치(K2, METAL-ANALYSIS MA-34)의 함수 객체가 `-bitcodeData`로 준 AIR 비트코드 래퍼입니다(MA-36). 번들이 파이프라인을 만들 때 받는 입력과 같은 형식입니다.

| 항목 | 내용 |
| ---- | ---- |
| 원본 | `tests/metal/kernels/*.metal`(이 저장소, MIT) |
| `source` | `newLibraryWithSource:`로 만든 라이브러리의 함수(Metal의 `MTLCompilerService`가 컴파일) |
| `metallib` | `tests/metal/kernels/build.sh`가 만든 metallib을 `newLibraryWithURL:`로 읽은 함수 |
| 컴파일러 | Apple metal 32023.864 (Metal Toolchain 17C7003j, MA-24), 대상 macOS 15.0, AIR 2.7 |
| 만든 명령 | `SRCLIB_DUMP_DIR=<폴더> VVMETAL_ENABLE=1 build/metal-tools/srclib tests/metal/kernels/<커널>.metal build/metal-kernels/<커널>.metallib` (overlay, 2026-12-04, WI-12.002) |
| 형식 | LLVM Bitcode Wrapper: magic `0x0B17C0DE`, version 0, offset 20, CPU 형식 `0xFFFFFFFF`, 비트코드 뒤 8바이트 채움 |

커널 소스를 바꾸면 위 명령으로 다시 만들고, 이 표의 컴파일러 버전을 고칩니다.

## 지원 범위 밖 기능 fixture (WI-12.007)

`unsupported.<커널>.bc`는 `unsupported.metal`의 커널 6개(텍스처, 원자 연산, 수학 함수, half, uchar, SIMD 그룹 함수)를 위와 같은 장치·컴파일러로 `newLibraryWithSource:` 컴파일한 함수의 비트코드입니다. 변환하면 기능 이름을 담은 `VVAIR2SPV_UNSUPPORTED`로 끝나야 합니다(`UnsupportedTests.cpp`, REQ-101). 무작위 입력 시험(`FuzzTests.cpp`)도 이 6개를 입력으로 씁니다.

| 항목 | 내용 |
| ---- | ---- |
| 만든 명령 | `SRCLIB_DUMP_DIR=<폴더> VVMETAL_ENABLE=1 build/metal-tools/srclib converter/tests/fixtures/unsupported.metal` (overlay, 2026-12-04) |
| 파일 이름 | 명령이 쓴 `<커널>.source.bc`를 `unsupported.<커널>.bc`로 바꿈 |

## 정점·조각 fixture (WI-15.004)

`render.<함수>.bc`는 `render.metal`의 정점 함수 3개(`solid_vertex`, `buffer_vertex`, `attribute_vertex`)와 조각 함수 4개(`solid_fragment`, `color_fragment`, `flat_fragment`, `builtin_fragment`)를 위와 같은 장치로 `newLibraryWithSource:` 컴파일한 함수의 비트코드입니다. `RenderTests.cpp`가 변환해 `render_<함수>.spv`로 남기고, 리눅스 `converter/run-render.sh`(`tools/render-run.cpp`)가 그려 기준 픽셀과 비교합니다.

| 항목 | 내용 |
| ---- | ---- |
| 컴파일러 | `Apple metal version 32023.622 (metalfe-32023.622)`(VM의 `MTLCompilerService`, AIR 2.7, 대상 macOS 15.8) |
| 만든 명령 | `SRCLIB_DUMP_DIR=<폴더> VVMETAL_ENABLE=1 build/metal-tools/srclib converter/tests/fixtures/render.metal` (overlay, 2026-12-06) |
| 파일 이름 | 명령이 쓴 `<함수>.source.bc`를 `render.<함수>.bc`로 바꿈 |

## 텍스처·수학 fixture (WI-15.005)

`texture.<함수>.bc`는 `texture.metal`의 함수 13개(정점 `quad_vertex`, 조각 11개, 계산 `texture_kernel`)를 위와 같은 장치로 `newLibraryWithSource:` 컴파일한 함수의 비트코드입니다. `TextureTests.cpp`가 변환해 `texture_<함수>.spv`로 남기고(조각은 `quad_vertex`에 이음), 리눅스 `converter/run-render.sh`가 그려 기준 픽셀과 비교합니다.

| 항목 | 내용 |
| ---- | ---- |
| 컴파일러 | `Apple metal version 32023.622 (metalfe-32023.622)`(VM의 `MTLCompilerService`, AIR 2.7) |
| 만든 명령 | `SRCLIB_DUMP_DIR=<폴더> VVMETAL_ENABLE=1 build/metal-tools/srclib converter/tests/fixtures/texture.metal` (overlay, 2026-12-06) |
| 파일 이름 | 명령이 쓴 `<함수>.source.bc`를 `texture.<함수>.bc`로 바꿈 |

## 구조화 제어 흐름 fixture (WI-16.002)

`control.<이름>.bc`는 `control.metal`의 계산 커널 8개(짧은 회로, 이른 반환, `switch`, `switch` 경우 넘어감, 갈래 안의 break, 반복문 안의 return, 갈래 안의 continue, 겹친 반복문 안쪽의 return)를 위와 같은 장치로 `newLibraryWithSource:` 컴파일한 함수의 비트코드입니다. `ControlFlowTests.cpp`가 변환해 `control_<이름>.spv`로 남기고, 리눅스 `converter/run-kernels.sh`(`tools/kernel-run.cpp`)가 실행해 `control_reference.h`의 CPU 기준값과 비교합니다. VM에서는 `tests/metal/mtlcompute.m`이 같은 소스를 번들로 실행해 같은 기준값과 비교합니다.

| 항목 | 내용 |
| ---- | ---- |
| 컴파일러 | `Apple metal version 32023.622 (metalfe-32023.622)`(VM의 `MTLCompilerService`, AIR 2.7) |
| 만든 명령 | `SRCLIB_DUMP_DIR=<폴더> VVMETAL_ENABLE=1 build/metal-tools/srclib converter/tests/fixtures/control.metal` (overlay, 2026-12-06) |
| 파일 이름 | 명령이 쓴 `control_<이름>.source.bc`를 `control.<이름>.bc`로 바꿈 |

## 작은 빈틈 fixture (WI-16.003)

`gap.<이름>.bc`는 `gap.metal`의 함수 9개(계산 `integer_math`·`bool_convert`·`thread_index`·`thread_index_short`·`pack_grid`·`int_texture`, 정점 `point_vertex`, 조각 `point_fragment`·`uint_texture_fragment`)를 위와 같은 장치로 `newLibraryWithSource:` 컴파일한 함수의 비트코드입니다. `GapTests.cpp`가 변환해 `gap_<이름>.spv`로 남기고, 리눅스 `converter/run-kernels.sh`(버퍼 커널, 기준값 `gap_reference.h`)와 `converter/run-render.sh`(텍스처·점)가 실행해 비교합니다. VM에서는 `tests/metal/mtlcompute.m`(버퍼 커널)과 `tests/metal/mtlrender.m`(점, uint 텍스처)이 같은 소스를 번들로 실행합니다.

| 항목 | 내용 |
| ---- | ---- |
| 컴파일러 | `Apple metal version 32023.622 (metalfe-32023.622)`(VM의 `MTLCompilerService`, AIR 2.7) |
| 만든 명령 | `SRCLIB_DUMP_DIR=<폴더> VVMETAL_ENABLE=1 build/metal-tools/srclib converter/tests/fixtures/gap.metal` (overlay, 2026-12-06) |
| 파일 이름 | 명령이 쓴 `gap_<이름>.source.bc`를 `gap.<이름>.bc`로 바꿈 |

## 함수 호출 fixture (WI-17.001)

`call.<이름>.bc`는 `call.metal`의 함수 3개(계산 `value`·`pointer`, 조각 `texture_fragment`)를 위와 같은 장치로 `newLibraryWithSource:` 컴파일한 함수의 비트코드입니다. 셋 다 `noinline` 함수를 부르는 호출이 비트코드에 남아 있습니다(값 인자와 여러 반환, 함수 안의 호출, 장치 포인터 인자, void 함수, 텍스처·샘플러 인자). `CallTests.cpp`가 변환해 `call_<이름>.spv`로 남기고, 리눅스 `converter/run-kernels.sh`(기준값 `call_reference.h`)와 `converter/run-render.sh`가 실행해 비교합니다. VM에서는 `tests/metal/mtlcompute.m`이 버퍼 커널 2개를 번들로 실행합니다.

| 항목 | 내용 |
| ---- | ---- |
| 컴파일러 | `Apple metal version 32023.622 (metalfe-32023.622)`(VM의 `MTLCompilerService`, AIR 2.7) |
| 만든 명령 | `SRCLIB_DUMP_DIR=<폴더> VVMETAL_ENABLE=1 build/metal-tools/srclib converter/tests/fixtures/call.metal` (overlay, 2026-12-06) |
| 파일 이름 | 명령이 쓴 `call_<이름>.source.bc`를 `call.<이름>.bc`로 바꿈 |

## 지역 변수 fixture (WI-17.002)

`local.<이름>.bc`는 `local.metal`의 계산 커널 3개(`reference`: noinline 함수에 참조로 넘기는 `int`, `array`: 동적 첨자를 쓰는 `int[16]`, `struct`: noinline 함수에 참조로 넘기는 구조체)를 위와 같은 장치로 `newLibraryWithSource:` 컴파일한 함수의 비트코드입니다. 셋 다 `alloca`가 남아 있습니다. `LocalTests.cpp`가 변환해 `local_<이름>.spv`로 남기고, 리눅스 `converter/run-kernels.sh`(기준값 `local_reference.h`)와 VM `tests/metal/mtlcompute.m`이 실행해 비교합니다.

| 항목 | 내용 |
| ---- | ---- |
| 컴파일러 | `Apple metal version 32023.622 (metalfe-32023.622)`(VM의 `MTLCompilerService`, AIR 2.7) |
| 만든 명령 | `SRCLIB_DUMP_DIR=<폴더> VVMETAL_ENABLE=1 build/metal-tools/srclib converter/tests/fixtures/local.metal` (overlay, 2026-12-06) |
| 파일 이름 | 명령이 쓴 `local_<이름>.source.bc`를 `local.<이름>.bc`로 바꿈 |

## 텍스처 표본 보강 fixture (WI-17.003)

`sample.<이름>.bc`는 `sample.metal`의 조각 함수 3개(`3d_fragment`: `texture3d` 표본, `minmax3_fragment`: `fmax3`·`fmin3`·`fmedian3`, `half_derivative_fragment`: half 값의 `fwidth`)를 위와 같은 장치로 `newLibraryWithSource:` 컴파일한 함수의 비트코드입니다. `SampleTests.cpp`가 `texture.metal`의 `quad_vertex`와 같은 varying 이름으로 이어 변환해 `sample_<이름>.spv`로 남기고, 리눅스 `converter/run-render.sh`가 그려 기준 픽셀과 비교합니다. 같은 내장 입력을 받는 인자 둘(`[[position]]` 둘)은 Metal 소스로 만들 수 없어 같은 파일의 IR 시험으로 봅니다.

| 항목 | 내용 |
| ---- | ---- |
| 컴파일러 | `Apple metal version 32023.622 (metalfe-32023.622)`(VM의 `MTLCompilerService`, AIR 2.7) |
| 만든 명령 | `SRCLIB_DUMP_DIR=<폴더> VVMETAL_ENABLE=1 build/metal-tools/srclib converter/tests/fixtures/sample.metal` (overlay, 2026-12-06) |
| 파일 이름 | 명령이 쓴 `sample_<이름>.source.bc`를 `sample.<이름>.bc`로 바꿈 |

## 원자 연산 fixture (WI-27.002)

`atomic.<함수>.bc`는 `atomic.metal`의 커널 6개(`atomic_add_sub`, `atomic_min_max`, `atomic_exchange_cas`, `atomic_counter`, `atomic_threadgroup`, `atomic_float_add`)를 위와 같은 장치로 `newLibraryWithSource:` 컴파일한 함수의 비트코드입니다. `AtomicTests.cpp`가 변환해 `atomic_<함수>.spv`로 남기고, 리눅스 `converter/run-kernels.sh`(`tools/kernel-run.cpp`)와 VM의 `tests/metal/mtlcompute.m`이 실행해 `atomic_reference.h`의 기준값과 비교합니다. `unsupported.uses_atomic.bc`는 이때부터 변환되어야 합니다.

| 항목 | 내용 |
| ---- | ---- |
| 컴파일러 | VM의 `MTLCompilerService`(AIR 2.7, 대상 macOS 15.8) |
| 만든 명령 | `SRCLIB_DUMP_DIR=<폴더> VVMETAL_ENABLE=1 build/metal-tools/srclib converter/tests/fixtures/atomic.metal` (overlay, 2026-12-10) |
| 파일 이름 | 명령이 쓴 `atomic_<함수>.source.bc`를 `atomic.<함수>.bc`로 바꿈 |

## 8·16비트 쓰기와 깊이·기울기 표본 fixture (WI-27.008)

`narrow.<함수>.bc`는 `narrow.metal`의 커널 5개(`narrow_bytes`, `narrow_shorts`, `narrow_vectors`, `narrow_local`, `narrow_threadgroup`)이고, `NarrowDepthTests.cpp`가 변환해 `narrow_<함수>.spv`로 남기면 리눅스 `converter/run-kernels.sh`와 VM의 `tests/metal/mtlcompute.m`이 `narrow_reference.h`의 기준값과 비교합니다. `depth.<함수>.bc`는 `depth.metal`의 커널 3개(`depth_compare`, `depth_sampler_argument`, `sample_gradient`)이고 리눅스에서는 변환과 spirv-val만, VM의 `tests/metal/mtlsample.m`이 실행해 CPU 값과 비교합니다. `unsupported.uses_offset.bc`는 `unsupported.metal`에 더한 상수가 아닌 표본 오프셋 커널이고(받지 않는 기능으로 남은 것), `uses_half`·`uses_char`는 이때부터 변환되어야 합니다.

| 항목 | 내용 |
| ---- | ---- |
| 컴파일러 | VM의 `MTLCompilerService`(AIR 2.7, 대상 macOS 15.8) |
| 만든 명령 | `SRCLIB_DUMP_DIR=<폴더> VVMETAL_ENABLE=1 build/metal-tools/srclib converter/tests/fixtures/<narrow|depth|unsupported>.metal` (overlay, 2026-12-10) |
| 파일 이름 | `narrow_<함수>.source.bc` → `narrow.<함수>.bc`, `<함수>.source.bc` → `depth.<함수>.bc`, `uses_offset.source.bc` → `unsupported.uses_offset.bc` |

## AIR v28 읽기 형식 fixture (WI-28.008)

`v28.<이름>.bc`는 macOS 26.7.3(`25G342`)의 런타임 컴파일러가 `texture.metal`·`gap.metal`·`depth.metal`을 컴파일한 함수 5개(`read_fragment`, `texture_kernel`, `gap_uint_texture_fragment`, `gap_int_texture`, `depth_compare`)의 비트코드입니다. 대상은 `air64_v28-apple-macosx26.7.0`이고, 텍스처 읽기 호출에 `@air.get_read_sampler()`의 샘플러 포인터와 오프셋 인자가 더 붙습니다. `V28Tests.cpp`가 같은 함수의 v27 fixture와 같은 옵션으로 바꿔 SPIR-V가 낱말까지 같은지 보고, `v28_<이름>.spv`로 남겨 spirv-val을 거칩니다.

| 항목 | 내용 |
| ---- | ---- |
| 컴파일러 | Tahoe 시험 VM의 `MTLCompilerService`(AIR v28, 대상 macOS 26.7) |
| 만든 명령 | `SRCLIB_DUMP_DIR=<폴더> VVMETAL_ENABLE=1 build/metal-tools/srclib converter/tests/fixtures/<texture|gap|depth>.metal` (Tahoe 시험 VM, 2026-12-11) |
| 파일 이름 | `<함수>.source.bc`(gap은 `gap_<함수>.source.bc`) → `v28.<이름>.bc`(gap의 이름은 `gap_`를 뺀 것) |

## macOS 13·14 컴파일러 fixture (WI-28.009)

`a14.<이름>.bc`는 macOS 14.8.9(`23J631`), `a13.<이름>.bc`는 macOS 13.7.8(`22H730`)의 런타임 컴파일러(`air64-apple-macosx14.8.0`·`13.7.0`)가 만든 함수입니다. 두 빌드 모두 `constexpr sampler`를 `[2 x i64]`가 아닌 `i64` 하나로 두고, 13은 `switch (a & 15)`를 `trunc i32 → i4`와 `switch i4`로 만듭니다. `AirVersionTests.cpp`가 상수 샘플러 함수는 macOS 15 fixture와 SPIR-V·binding을 비교하고, `a13.switch`·`a13.switch_fallthrough`는 `a13_control_<이름>.spv`로 남겨 리눅스 `converter/run-kernels.sh`가 `control_reference.h`의 기준값과 비교합니다.

| 항목 | 내용 |
| ---- | ---- |
| 컴파일러 | Sonoma·Ventura 시험 VM의 `MTLCompilerService`(AIR `air64`, 대상 macOS 14.8·13.7) |
| 만든 명령 | `SRCLIB_DUMP_DIR=<폴더> VVMETAL_ENABLE=1 build/metal-tools/srclib converter/tests/fixtures/<texture|depth|control>.metal` (시험 VM, 2026-12-12) |
| 파일 이름 | `a14.constant_sampler_fragment`·`a14.half_fragment`·`a14.depth_compare`·`a13.constant_sampler_fragment`는 함수 이름, `control_<이름>.source.bc` → `a13.<이름>.bc` |

## 격자와 인자 정보 fixture (WI-29.010)

`grid.<이름>.bc`는 `grid.metal`의 커널 3개(`grid_values`, `grid_narrow`, `grid_arguments`)입니다. `GridTests.cpp`가 변환해 `grid_<이름>.spv`로 남기고 인자 정보를 확인하면, 리눅스 `converter/run-kernels.sh`와 VM의 `tests/metal/mtlgrid.m`이 `grid_reference.h`의 CPU 기준값과 비교합니다.

| 항목 | 내용 |
| ---- | ---- |
| 컴파일러 | `Apple metal version 32023.622 (metalfe-32023.622)`(VM의 `MTLCompilerService`, AIR 2.7) |
| 만든 명령 | `SRCLIB_DUMP_DIR=<폴더> VVMETAL_ENABLE=1 build/metal-tools/srclib converter/tests/fixtures/grid.metal` (개발 VM, 2026-12-13) |
| 파일 이름 | `grid_<이름>.source.bc` → `grid.<이름>.bc` |

## 포인터·연결 함수 fixture (WI-29.010b)

`pointer.<이름>.bc`는 `pointer.metal`의 커널 7개, `linked.<이름>.bc`는 `linked_kernel.metal`의 커널과 `linked_functions.metal`의 visible 함수 2개입니다. `PointerTests.cpp`가 변환해 `pointer_<이름>.spv`·`linked_kernel.spv`로 남기면, 리눅스 `converter/run-kernels.sh`와 VM의 `tests/metal/mtlreach.m`이 `pointer_reference.h`의 CPU 기준값과 비교합니다. `unsupported.uses_level_offset.bc`는 `unsupported.metal`에 더한 커널이고, 전에 지원하지 않던 `uses_offset`은 이제 변환됨을 확인하는 데 씁니다.

| 항목 | 내용 |
| ---- | ---- |
| 컴파일러 | `Apple metal version 32023.622 (metalfe-32023.622)`(VM의 `MTLCompilerService`, AIR 2.7) |
| 만든 방법 | `pointer`는 `SRCLIB_DUMP_DIR=<폴더> VVMETAL_ENABLE=1 build/metal-tools/srclib`, 나머지는 같은 장치의 `newLibraryWithSource:` 함수 객체에서 `-bitcodeData`를 파일로 저장 (개발 VM, 2026-12-13) |

## 앱 기능 fixture (WI-30.005~010)

`appfeature.<이름>.bc`는 `appfeature.metal`의 함수(큐브 배열, texture buffer, 다중 표본)입니다. `AppFeatureTests.cpp`가 변환해 `feature_<이름>.spv`로 남기면 `spirv-val`로 검사하고, 값은 VM의 `tests/metal/mtlfeature.m`이 CPU 기준값과 비교합니다.

| 항목 | 내용 |
| ---- | ---- |
| 컴파일러 | `Apple metal version 32023.622 (metalfe-32023.622)`(VM의 `MTLCompilerService`, AIR 2.7) |
| 만든 명령 | `SRCLIB_DUMP_DIR=<폴더> VVMETAL_ENABLE=1 build/metal-tools/srclib converter/tests/fixtures/appfeature.metal` (개발 VM, 2026-12-15) |
| 파일 이름 | `feature_<이름>.source.bc` → `appfeature.<이름>.bc`. argument buffer 함수는 `argbuffer.metal`에서 같은 방법으로 만든 `argbuffer.<이름>.bc`(WI-30.009에서 씀) |

## 테셀레이션 fixture (WI-32.006)

`tess.<이름>.bc`는 `tess.metal`의 테셀레이션 뒤 정점 함수 4개입니다: 제어점을 버퍼에서 `patch_id`로 읽는 `tess_triangle`·`tess_quad`, stage_in 제어점과 패치 속성을 읽는 `tess_control_points`, 버퍼 값으로 제어점을 고르는 `tess_dynamic_point`. `TessTests.cpp`가 TES로 변환해 `tess_<이름>_p<분할>w<감는 방향>.spv`로 남기면 `spirv-val`로 검사합니다. 그림은 VM의 `tests/metal/mtlfeature.m`이 확인합니다.

| 항목 | 내용 |
| ---- | ---- |
| 컴파일러 | `Apple metal version 32023.622 (metalfe-32023.622)`(VM의 `MTLCompilerService`, AIR 2.7) |
| 만든 명령 | `SRCLIB_DUMP_DIR=<폴더> VVMETAL_ENABLE=1 build/metal-tools/srclib converter/tests/fixtures/tess.metal` (개발 VM, 2026-12-16) |
| 파일 이름 | `tess_<이름>.source.bc` → `tess.<이름>.bc` |
