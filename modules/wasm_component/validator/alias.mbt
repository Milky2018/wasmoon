///|
/// Component alias section (Section 6) validation on `ComponentScope`.

///|
fn ComponentScope::validate_alias_target(
  self : ComponentScope,
  a : @component.Alias,
) -> Unit raise ComponentValidationError {
  match a.target {
    Export(instance_idx, name) => {
      if instance_idx < 0 || instance_idx >= self.counts.instance {
        raise InvalidInstanceIndex(instance_idx)
      }
      if self.instances.get(instance_idx).bind(entry => entry.signature)
        is Some(s) {
        match s.exports.get(name) {
          Some(sort) =>
            if sort != a.sort {
              raise AliasTargetMismatch("instance export \{name}")
            }
          None => raise MissingInstanceExport(instance_idx, name)
        }
      }
    }
    CoreExport(core_instance_idx, name) => {
      if core_instance_idx < 0 || core_instance_idx >= self.counts.core_instance {
        raise InvalidCoreInstanceIndex(core_instance_idx)
      }
      if self.core_instances
        .get(core_instance_idx)
        .bind(entry => entry.export_kinds)
        is Some(map) {
        match map.get(name) {
          Some(kind) =>
            match a.sort {
              Core(core_sort) if core_sort == kind => ()
              _ => raise AliasTargetMismatch("core export \{name}")
            }
          None => raise MissingCoreInstanceExport(core_instance_idx, name)
        }
      }
    }
    Outer(ct, idx) => {
      if ct < 0 || ct > self.type_outers.length() {
        raise SectionParseError(6, "invalid outer alias count of \{ct}")
      }
      if ct == 0 {
        self.check_sortidx({ sort: a.sort, idx, })
      }
    }
  }
}

///|
fn ComponentScope::validate_type_alias(
  self : ComponentScope,
  target : @component.AliasTarget,
) -> Unit raise ComponentValidationError {
  let pending_known_sig : TypeSig? = match target {
    Export(instance_idx, name) =>
      self.instances
      .get(instance_idx)
      .bind(entry => entry.type_signatures)
      .bind(signatures => signatures.get(name))
    Outer(0, idx) => self.known_type_sigs.get(idx)
    _ => None
  }

  let new_idx = match target {
    Outer(0, idx) => self.clone_type_slot(idx)
    Outer(ct, idx) => {
      let outer_td = outer_type_of_alias(self.type_outers, ct, idx)
      let defining_types = match self.get_outer_slot(ct, idx) {
        Some(slot) => self.defining_types_and_rids(slot).0
        None => self.type_outers[ct - 1]
      }
      if outer_td is Some(td) &&
        typedef_refers_to_resource(td, defining_types, Map([])) {
        raise SectionParseError(
          6, "refers to resources not defined in the current component",
        )
      }
      self.alias_outer_type_slot(ct, idx, outer_td)
    }
    Export(instance_idx, name) => {
      let tmap = self.instances
        .get(instance_idx)
        .bind(entry => entry.exported_types)
      match tmap.bind(map => map.get(name)) {
        Some(Existing(idx)) => self.clone_type_slot(idx)
        Some(Resource(rid)) =>
          self.push_type_slot(
            Some(ResourceType(-1, 0x7f, None, HostDefined)),
            resource_id=Some(rid),
          )
        Some(Opaque) => {
          let new_td = self.instances
            .get(instance_idx)
            .bind(entry => entry.type_signatures)
            .bind(sm => sm.get(name))
            .bind(sig => {
              typedef_of_typesig(
                sig,
                self.type_table,
                self.resource_ids,
                Some(self.named_types),
              )
            })
          self.push_type_slot(new_td)
        }
        None => self.push_type_slot(None)
      }
    }
    CoreExport(_, _) => self.push_type_slot(None)
  }

  if pending_known_sig is Some(signature) {
    self.set_known_type_sig(new_idx, signature)
  }

  if target is Export(instance_idx, _) &&
    self.instances.get(instance_idx) is Some(entry) &&
    entry.in_interface {
    self.named_types.set(new_idx, 1)
  }
}

///|
fn ComponentScope::aliased_component_size(
  self : ComponentScope,
  target : @component.AliasTarget,
) -> Int32 {
  guard target is Outer(ct, idx) else { return 1 }
  if ct == 0 {
    self.components.get(idx).map(entry => entry.size).unwrap_or(1)
  } else {
    let depth = ct - 1
    if depth >= 0 &&
      depth < self.component_outers.length() &&
      self.component_outers[depth].get(idx) is Some(entry) {
      entry.size
    } else {
      1
    }
  }
}

///|
fn ComponentScope::validate_non_type_alias(
  self : ComponentScope,
  a : @component.Alias,
) -> Unit raise ComponentValidationError {
  count_alias(a.sort, self.counts)
  match a.sort {
    Func => {
      let mut new_ft : @component.FuncType? = None
      let mut new_sig : FuncSigShape? = None
      match a.target {
        Outer(0, idx) => {
          new_ft = self.func_types.get(idx).bind(v => v)
          new_sig = self.func_sig_shapes.get(idx).bind(v => v)
        }
        Export(instance_idx, name) =>
          new_sig = self.instances
            .get(instance_idx)
            .bind(entry => entry.function_signatures)
            .bind(map => map.get(name))
        _ => ()
      }
      self.func_types.push(new_ft)
      self.func_sig_shapes.push(new_sig)
    }
    Value => {
      let (val_sig, eq_id) = match a.target {
        Outer(0, idx) =>
          (
            self.value_types.get(idx).bind(v => v),
            self.value_eq_groups
            .get(idx)
            .unwrap_or_else(() => self.alloc_value_eq_id()),
          )
        Export(instance_idx, name) => {
          let sig = self.instances
            .get(instance_idx)
            .bind(entry => entry.value_signatures)
            .bind(map => map.get(name))
          let id = match
            self.instances
            .get(instance_idx)
            .bind(entry => entry.value_eq_ids)
            .bind(map => map.get(name)) {
            Some(existing_id) => existing_id
            None =>
              match
                self.instance_export_value_eq_ids.get((instance_idx, name)) {
                Some(cached_id) => cached_id
                None => {
                  let fresh = self.alloc_value_eq_id()
                  self.instance_export_value_eq_ids.set(
                    (instance_idx, name),
                    fresh,
                  )
                  fresh
                }
              }
          }
          (sig, id)
        }
        _ => (None, self.alloc_value_eq_id())
      }
      self.value_types.push(val_sig)
      self.value_eq_groups.push(eq_id)
    }
    Instance => {
      let entry = match a.target {
        Outer(0, idx) =>
          self.instances.get(idx).unwrap_or_else(InstanceIndexEntry::unknown)
        Export(instance_idx, name) =>
          match self.instances.get(instance_idx) {
            Some(parent) =>
              match parent.nested_instances.bind(m => m.get(name)) {
                Some(nested_entry) =>
                  {
                    ..nested_entry,
                    in_interface: parent.in_interface ||
                    nested_entry.in_interface,
                  }
                None =>
                  {
                    ..InstanceIndexEntry::unknown(),
                    signature: parent.signature.bind(sig => sig.nested.get(name)),
                    type_signatures: parent.nested_type_signatures.bind(m => {
                      m.get(name)
                    }),
                    function_signatures: parent.nested_function_signatures.bind(m => {
                        m.get(name)
                      },
                    ),
                    in_interface: parent.in_interface,
                  }
              }
            None => InstanceIndexEntry::unknown()
          }
        _ => InstanceIndexEntry::unknown()
      }
      self.instances.push(entry)
    }
    Component => {
      let entry = match a.target {
        Outer(0, idx) =>
          self.components
          .get(idx)
          .unwrap_or_else(() => ComponentIndexEntry::unknown(1))
        Outer(ct, idx) if ct >= 1 =>
          self.component_outers
          .get(ct - 1)
          .bind(scope => scope.get(idx))
          .unwrap_or_else(() => {
            ComponentIndexEntry::unknown(self.aliased_component_size(a.target))
          })
        Export(instance_idx, name) =>
          self.instances
          .get(instance_idx)
          .bind(inst => inst.exported_components)
          .bind(m => m.get(name))
          .unwrap_or_else(() => ComponentIndexEntry::unknown(1))
        _ => ComponentIndexEntry::unknown(self.aliased_component_size(a.target))
      }
      self.components.push(entry)
    }
    Core(0x11) => {
      let mod_entry = match a.target {
        Outer(0, idx) =>
          self.core_modules
          .get(idx)
          .unwrap_or_else(CoreModuleIndexEntry::unknown)
        Export(instance_idx, name) =>
          self.instances
          .get(instance_idx)
          .bind(inst => inst.exported_core_modules)
          .bind(m => m.get(name))
          .unwrap_or_else(CoreModuleIndexEntry::unknown)
        _ => CoreModuleIndexEntry::unknown()
      }
      self.core_modules.push(mod_entry)
    }
    Core(0x10) | Core(0x05) => {
      let signature = match a.target {
        Outer(0, index) => self.core_types[index]
        Outer(count, index) =>
          outer_core_type_of_alias(self.core_type_outers, count, index)
        _ => raise AliasTargetMismatch("core type")
      }
      self.core_types.push(signature)
    }
    Core(0x00) => {
      let core_ft = match a.target {
        CoreExport(core_instance_idx, name) =>
          match
            self.core_instances
            .get(core_instance_idx)
            .bind(entry => entry.export_types)
            .bind(map => map.get(name)) {
            Some(Func(ft)) => Some(ft)
            _ => None
          }
        _ => None
      }
      self.core_func_types.push(core_ft)
    }
    Core(0x02) => {
      let core_mt = match a.target {
        CoreExport(core_instance_idx, name) =>
          match
            self.core_instances
            .get(core_instance_idx)
            .bind(entry => entry.export_types)
            .bind(map => map.get(name)) {
            Some(Memory(mt)) => Some(mt)
            _ => None
          }
        _ => None
      }
      self.core_memory_types.push(core_mt)
    }
    _ => ()
  }
}

///|
fn ComponentScope::validate_aliases(
  self : ComponentScope,
  aliases : Array[@component.Alias],
) -> Unit raise ComponentValidationError {
  for a in aliases {
    if a.sort is Core(0x12) {
      raise UnsupportedCoreSort(0x12)
    }
    self.validate_alias_target(a)
    if a.sort is Type {
      self.validate_type_alias(a.target)
    } else {
      self.validate_non_type_alias(a)
    }
  }
}
