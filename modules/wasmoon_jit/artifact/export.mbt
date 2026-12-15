///|
pub using @compiler {
  decode,
  decode_mapped,
  encode,
  image_layout,
  type ArtifactDecodeError,
  type ArtifactEncodeError,
  type Artifact,
  type CallBinding,
  type CodeModel,
  type CompatibilityManifest,
  type CompilationPolicy,
  type CpuFeature,
  type DecodeLimits,
  type Digest,
  type FunctionCode,
  type FunctionIdentity,
  type ImageLayout,
  type ImportIdentity,
  type ModuleIdentity,
  type OperatingSystemAbi,
  type OptimizationLevel,
  type PointerWidth,
  type TargetSpec,
  type ExternalSymbol,
  type Relocation,
  type RelocationTarget,
  type Signature,
  type SourceSite,
}

///|
pub const FORMAT_VERSION : Int32 = @compiler.FORMAT_VERSION
