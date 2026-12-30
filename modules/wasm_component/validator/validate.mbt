///|
/// Top-level Component Model structural validator and instantiation evidence.

///|
fn check_duplicate_core_imports(
  imports : Array[@types.Import],
) -> Unit raise ComponentValidationError {
  let seen_imports : Map[String, Int32] = Map([])
  for imp in imports {
    let key = "\{imp.mod_name}:\{imp.name}"
    if seen_imports.get(key) is Some(_) {
      raise CoreModuleError("duplicate import name `\{key}`")
    }
    seen_imports.set(key, 1)
  }
}

///|
fn ComponentScope::validate_core_module(
  self : ComponentScope,
  payload : Bytes,
) -> Unit raise ComponentValidationError {
  if self.core_modules is Some(modules) && modules.get(payload) is Some(cached) {
    return self.register_core_module(cached)
  }
  if @component.sniff_binary_kind(payload) != Some(CoreModule) {
    raise CoreModuleParseError("unknown binary version")
  }
  let skeleton = @parser.parse_module_skeleton(payload) catch {
    e => raise CoreModuleParseError("parse core module: \{e}")
  }
  let validated = @core_validator.ValidatedModule::from_skeleton(
    skeleton,
    features=self.cfg.features,
    with_context=true,
  ) catch {
    Parse(e) => raise CoreModuleParseError("parse core module: \{e}")
    Validate(error) => {
      check_duplicate_core_imports(skeleton.declarations().imports)
      let detail = match error {
        WithContext(ctx) => ctx.format().trim_end().to_owned()
        _ => error.to_string()
      }
      raise CoreModuleError(
        "core module[\{self.counts.core_module}]: \{detail}",
      )
    }
  }
  if self.core_modules is Some(modules) {
    modules[payload] = validated
  }
  self.register_core_module(validated)
}

///|
fn ComponentScope::register_core_module(
  self : ComponentScope,
  validated : @core_validator.ValidatedModule,
) -> Unit raise ComponentValidationError {
  let core_mod = validated.header_snapshot()
  check_duplicate_core_imports(core_mod.imports)
  let exports : Map[String, Int32] = Map([])
  let export_types : Map[String, CoreExternType] = Map([])
  let module_subtypes = module_subtypes_table(core_mod)
  for ex in core_mod.exports {
    match ex.desc {
      Func(_) => exports.set(ex.name, 0x00)
      Table(_) => exports.set(ex.name, 0x01)
      Memory(_) => exports.set(ex.name, 0x02)
      Global(_) => exports.set(ex.name, 0x03)
      Tag(_) => exports.set(ex.name, 0x04)
    }
    if core_export_type_of_module(core_mod, ex, module_subtypes) is Some(t) {
      export_types.set(ex.name, t)
    }
  }
  self.core.modules.push({
    definition: Some(core_mod),
    export_kinds: Some(exports),
    export_types: Some(export_types),
    import_types: None,
  })
  self.counts.core_module += 1
}

///|
fn ComponentScope::validate_core_instances(
  self : ComponentScope,
  declarations : Array[@component.CoreInstanceDecl],
) -> Unit raise ComponentValidationError {
  for inst in declarations {
    let mut export_map : Map[String, Int32]? = None
    let mut export_types : Map[String, CoreExternType]? = None
    match inst.expr {
      Instantiate(module_idx, args) => {
        if module_idx < 0 || module_idx >= self.counts.core_module {
          raise InvalidCoreModuleIndex(module_idx)
        }
        let entry = self.core.modules
          .get(module_idx)
          .unwrap_or_else(CoreModuleIndexEntry::unknown)
        export_map = entry.export_kinds
        export_types = entry.export_types
        let providers : Map[String, Int32] = Map([])
        let seen_arg_names : Map[String, Int32] = Map([])
        for a in args {
          self.check_sortidx(a.sortidx)
          if seen_arg_names.get(a.name) is Some(_) {
            raise CoreModuleError(
              "duplicate module instantiation argument named `\{a.name}`",
            )
          }
          seen_arg_names.set(a.name, 1)
          if a.sortidx.sort is Core(0x12) {
            providers.set(a.name, a.sortidx.idx)
          } else {
            raise SectionParseError(
              2, "expected core instance in module instantiation argument",
            )
          }
        }
        match entry.definition {
          Some(module_) => {
            let module_subtypes = module_subtypes_table(module_)
            for imp in module_.imports {
              check_core_module_provider(
                imp.mod_name,
                imp.name,
                core_import_type_of_module(module_, imp.desc, module_subtypes),
                providers,
                self.core.instances,
              )
            }
          }
          None =>
            if entry.import_types is Some(imports) {
              for imp in imports {
                check_core_module_provider(
                  imp.mod_name,
                  imp.name,
                  Some(imp.ty),
                  providers,
                  self.core.instances,
                )
              }
            }
        }
      }
      InlineExports(inline_exports) => {
        let map : Map[String, Int32] = Map([])
        let type_map : Map[String, CoreExternType] = Map([])
        for ex in inline_exports {
          self.check_sortidx(ex.sortidx)
          if map.get(ex.name) is Some(_) {
            raise DuplicateExportName(ex.name)
          }
          if ex.sortidx.sort is Core(core_sort) &&
            core_sort >= 0x00 &&
            core_sort <= 0x04 {
            map.set(ex.name, core_sort)
            if core_sort == 0x00 &&
              self.core.func_types.get(ex.sortidx.idx) is Some(Some(ft)) {
              type_map.set(ex.name, Func(ft))
            } else if core_sort == 0x01 &&
              self.core.table_types.get(ex.sortidx.idx) is Some(Some(tt)) {
              type_map.set(ex.name, Table(tt))
            } else if core_sort == 0x02 &&
              self.core.memory_types.get(ex.sortidx.idx) is Some(Some(mt)) {
              type_map.set(ex.name, Memory(mt))
            } else if core_sort == 0x03 &&
              self.core.global_types.get(ex.sortidx.idx) is Some(Some(gt)) {
              type_map.set(ex.name, Global(gt))
            } else if core_sort == 0x04 &&
              self.core.tag_types.get(ex.sortidx.idx) is Some(Some(te)) {
              type_map.set(ex.name, Tag(te))
            }
          } else {
            raise SectionParseError(2, "invalid sort in core inline instance")
          }
        }
        export_map = Some(map)
        export_types = Some(type_map)
      }
    }
    self.core.instances.push({ export_kinds: export_map, export_types, })
    self.counts.core_instance += 1
  }
}

///|
fn ComponentScope::validate_core_types(
  self : ComponentScope,
  payload : Bytes,
) -> Unit raise ComponentValidationError {
  let added = parse_core_type_section(
    payload,
    self.core.types,
    self.outers.core_types,
    self.core.subtype_pool,
  )
  self.counts.core_type += added
}

///|
fn ComponentScope::validate_types(
  self : ComponentScope,
  defs : Array[@component.TypeDef],
) -> Unit raise ComponentValidationError {
  let type_outers = [self.types.table, ..self.outers.types]
  let type_scope : TypeValidationScope = {
    cfg: self.cfg,
    type_outers,
    type_outer_depths: [self.depth, ..self.outers.type_depths],
    size_outers: [self.types.sizes, ..self.outers.type_sizes],
    component_depth: self.depth,
    core_type_outers: [self.core.types, ..self.outers.core_types],
    export_scopes: self
    .slot_frame_ids()
    .map(id => Concrete(self.types.slot_arena, id)),
  }
  for d in defs {
    type_scope.validate_typedef(d, allow_resource_defs=true)
    if d is ResourceType(_, _, Some(idx), _) {
      if idx < 0 || idx >= self.counts.core_func {
        raise SectionParseError(7, "function index out of bounds")
      }
      if self.core.func_types.get(idx) is Some(Some(fe)) {
        let expected : @types.FuncType = { params: [I32], results: [], }
        if fe.ft != expected {
          raise SectionParseError(7, "wrong signature for a destructor")
        }
      }
    }
    let size = effective_typedef_size(
      d,
      self.types.sizes,
      outer_sizes=self.outers.type_sizes,
    )
    if size > 100000 {
      raise SectionParseError(7, "effective type size exceeds the limit")
    }
    let depth = effective_typedef_depth(d, self.types.depths)
    if depth > 100 {
      raise SectionParseError(7, "type nesting is too deep")
    }
    let is_local_resource = d is ResourceType(_, _, _, _)
    let resource_id = if is_local_resource {
      let rid = self.alloc_resource_id()
      self.types.owned_resource_ids.set(rid, true)
      self.types.defined_resource_ids.set(rid, true)
      Some(rid)
    } else {
      None
    }
    ignore(
      self.push_type_slot(
        Some(d),
        is_local_resource~,
        resource_id~,
        size~,
        depth~,
      ),
    )
  }
}

///|
fn ComponentScope::validate_canons(
  self : ComponentScope,
  canons : Array[@component.Canon],
) -> Unit raise ComponentValidationError {
  for c in canons {
    self.validate_canon(c)
    count_canon(c, self.counts)
    match c {
      Lift(_, _, tyidx) =>
        match self.types.table[tyidx] {
          Some(FuncType(ft)) => {
            self.items.func_slots.push(self.get_local_slot(tyidx))
            self.items.func_sig_shapes.push(
              Some(
                self
                .func_sig_of_typeidx(tyidx)
                .unwrap_or_else(() => self.func_sig(ft, use_known=true)),
              ),
            )
          }
          _ => {
            self.items.func_slots.push(None)
            self.items.func_sig_shapes.push(None)
          }
        }
      _ => self.core.func_types.push(self.core_functype_for_canon(c))
    }
  }
}

///|
fn ComponentScope::validate_start(
  self : ComponentScope,
  start : @component.Start,
) -> Unit raise ComponentValidationError {
  if start.func_idx < 0 || start.func_idx >= self.counts.func {
    raise InvalidFuncIndex(start.func_idx)
  }
  let func_sig_opt = self.func_sig_at(start.func_idx)
  if func_sig_opt is Some(sig) {
    let expected_params = sig.params.length()
    let expected_results = if sig.result is Some(_) { 1 } else { 0 }
    if start.args.length() != expected_params {
      raise SectionParseError(
        9,
        "start function expects \{expected_params} arguments, found \{start.args.length()}",
      )
    }
    if start.results != expected_results {
      raise SectionParseError(
        9,
        "start function produces \{expected_results} results, found \{start.results}",
      )
    }
  } else if start.results < 0 || start.results > 1 {
    raise SectionParseError(
      9,
      "component start function cannot produce \{start.results} results",
    )
  }
  for i in 0..<start.args.length() {
    let arg = start.args[i]
    self.consume_value(arg, 9)
    if func_sig_opt is Some(sig) &&
      i < sig.params.length() &&
      self.values.types.get(arg).bind(v => v) is Some(actual) {
      let expected = sig.params[i].ty
      if expected != Other && actual != Other && actual != expected {
        if type_sig_has_resource_mismatch(expected, actual) {
          raise SectionParseError(9, "resource types are not the same")
        } else {
          raise SectionParseError(
            9,
            "value type mismatch for component start function argument \{i}",
          )
        }
      }
    }
  }
  let result_sig = func_sig_opt.bind(sig => sig.result)
  for _ in 0..<start.results {
    self.values.types.push(result_sig)
    self.values.eq_groups.push(self.alloc_value_eq_id())
  }
  self.counts.value += start.results
}

///|
fn validate_custom_section_payload(
  payload : Bytes,
) -> Unit raise ComponentValidationError {
  let mut pos = 0
  let mut shift = 0
  let mut name_len : UInt64 = 0UL
  let mut found_end = false
  while pos < payload.length() && shift < 35 {
    let byte = payload[pos].to_int()
    pos += 1
    if shift == 28 && (byte & 0x70) != 0 {
      raise SectionParseError(0, "integer representation too long")
    }
    name_len = name_len | ((byte & 0x7f).to_uint64() << shift)
    shift += 7
    if (byte & 0x80) == 0 {
      found_end = true
      break
    }
  }
  if !found_end {
    raise SectionParseError(0, "unexpected end-of-file")
  }
  let end_pos = pos.to_uint64() + name_len
  if end_pos > payload.length().to_uint64() {
    raise SectionParseError(0, "unexpected end-of-file")
  }
  ignore(@utf8.decode(payload[pos:end_pos.to_int()], ignore_bom=false)) catch {
    _ => raise SectionParseError(0, "malformed UTF-8 encoding")
  }
}

///|
fn validate_component_with_scope(
  component : @component.Component,
  scope : ComponentScope,
) -> ComponentIndexEntry raise ComponentValidationError {
  let mut saw_start = false
  for section in component.sections {
    match section {
      CoreModule(payload) => scope.validate_core_module(payload)
      CoreInstance(decls) => scope.validate_core_instances(decls)
      CoreType(payload) => scope.validate_core_types(payload)
      Component(nested) => {
        let nested_info = validate_component_with_scope(
          nested,
          scope.nested_scope(),
        ) catch {
          CoreModuleError(message) =>
            raise CoreModuleError(
              "component[\{scope.counts.component}] / \{message}",
            )
          error => raise error
        }
        scope.items.components.push(nested_info)
        scope.iface.export_size = add_type_size(
          scope.iface.export_size,
          nested_info.size,
        )
        scope.counts.component += 1
      }
      Instance(decls) => scope.validate_instances(decls)
      Alias(aliases) => scope.validate_aliases(aliases)
      Type(defs) => scope.validate_types(defs)
      Canon(canons) => scope.validate_canons(canons)
      Start(start) => {
        if saw_start {
          raise SectionParseError(9, "multiple start sections are not allowed")
        }
        saw_start = true
        scope.validate_start(start)
      }
      Import(imports) => scope.validate_imports(imports)
      Export(exports) => scope.validate_exports(exports)
      Custom(payload) => validate_custom_section_payload(payload)
      Value(_) =>
        raise SectionParseError(12, "component value section is not supported")
      Unknown(id, _) => raise SectionParseError(id, "malformed section id")
    }
  }
  scope.finish()
}

///|
pub fn validate_component(
  component : @component.Component,
) -> Unit raise ComponentValidationError {
  validate_component_with_config(
    component,
    ComponentValidationConfig::default(),
  )
}

///|
pub fn validate_component_with_config(
  component : @component.Component,
  cfg : ComponentValidationConfig,
) -> Unit raise ComponentValidationError {
  ignore(validate_component_with_scope(component, ComponentScope::root(cfg)))
}

///|
/// Validate a component and return evidence accepted by runtime instantiation.
pub fn validate_component_for_instantiation(
  component : @component.Component,
) -> ValidatedComponent raise ComponentValidationError {
  validate_component_for_instantiation_with_config(
    component,
    ComponentValidationConfig::default(),
  )
}

///|
/// Validate a component with the requested name policy and return evidence
/// accepted by runtime instantiation.
///
/// The evidence holds an immutable binary snapshot rebuilt from the
/// component's sections. The parsed snapshot is what gets validated, and the
/// runtime reparses exactly those bytes. Mutating the argument after this call
/// cannot invalidate the evidence.
pub fn validate_component_for_instantiation_with_config(
  component : @component.Component,
  cfg : ComponentValidationConfig,
) -> ValidatedComponent raise ComponentValidationError {
  let component_bytes = @component.encode_component(component)
  let snapshot = @component.parse_component(component_bytes) catch {
    e => raise section_decode_error(0, e, context="component snapshot: ")
  }
  let core_modules = Map([])
  ignore(
    validate_component_with_scope(
      snapshot,
      ComponentScope::root(cfg, core_modules~),
    ),
  )
  { component_bytes, core_modules, }
}
