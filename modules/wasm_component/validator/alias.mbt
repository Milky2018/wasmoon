///|
/// Component alias section (Section 6) validation on `ComponentScope`.

///|
fn ComponentScope::validate_alias_target(
  self : ComponentScope,
  a : @component.Alias,
) -> Unit raise ComponentValidationError {
  match a.target {
    Export(instance_idx, name) => {
      if a.sort is Core(core_sort) && core_sort != 0x11 {
        raise SectionParseError(6, "invalid sort for component export alias")
      }
      if instance_idx < 0 || instance_idx >= self.counts.instance {
        raise InvalidInstanceIndex(instance_idx)
      }
      if self.items.instances.get(instance_idx) is Some(inst) && inst.known {
        match inst.exports.get(name) {
          Some(ext) =>
            if ext.sort() != a.sort {
              raise AliasTargetMismatch("instance export \{name}")
            }
          None => raise MissingInstanceExport(instance_idx, name)
        }
      }
    }
    CoreExport(core_instance_idx, name) => {
      match a.sort {
        Core(0x00..<=0x04) => ()
        _ => raise SectionParseError(6, "invalid sort for core export alias")
      }
      if core_instance_idx < 0 || core_instance_idx >= self.counts.core_instance {
        raise InvalidCoreInstanceIndex(core_instance_idx)
      }
      if self.core.instances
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
      match a.sort {
        Type | Component | Core(0x10) | Core(0x05) | Core(0x11) => ()
        _ => raise SectionParseError(6, "invalid sort for outer alias")
      }
      if ct < 0 || ct > self.outers.types.length() {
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
  let mut pending_known_sig : TypeSig? = None
  let mut inherited_named_src : Int32? = None
  let new_idx = match target {
    Outer(0, idx) => {
      inherited_named_src = Some(idx)
      pending_known_sig = self.types.known_sigs.get(idx)
      self.clone_type_slot(idx)
    }
    Outer(ct, idx) => {
      let outer_td = outer_type_of_alias(self.outers.types, ct, idx)
      let outer_slot_opt = self.get_outer_slot(ct, idx)
      let refers_res = match outer_slot_opt {
        Some(slot) => {
          let rids : Map[Int32, Bool] = Map([])
          collect_slot_resource_ids(
            slot,
            self.types.slot_arena,
            () => self.alloc_resource_id(),
            () => self.alloc_value_eq_id(),
            rids,
            Map([]),
          )
          !rids.is_empty()
        }
        None =>
          outer_td is Some(td) &&
          typedef_refers_to_resource(td, self.outers.types[ct - 1], Map([]))
      }
      if refers_res {
        raise SectionParseError(
          6, "refers to resources not defined in the current component",
        )
      }
      self.alias_outer_type_slot(ct, idx, outer_td)
    }
    Export(instance_idx, name) =>
      match self.items.instances.get(instance_idx) {
        Some(entry) =>
          match entry.exports.get(name) {
            Some(Type(sig~, exported_info~, slot~, ..)) => {
              pending_known_sig = Some(sig)
              match exported_info {
                Some(Existing(idx)) => {
                  if entry.type_indices is Some(_) {
                    inherited_named_src = Some(idx)
                  }
                  self.clone_type_slot(idx)
                }
                Some(Resource(rid)) => {
                  let res_def_id = match sig {
                    Resource(_, def_id~) if def_id != 0 => Some(def_id)
                    _ => None
                  }
                  self.push_type_slot(
                    Some(ResourceType(-1, 0x7f, None, HostDefined)),
                    is_local_resource=self.types.defined_resource_ids.get(rid) ==
                      Some(true),
                    resource_id=Some(rid),
                    def_id=res_def_id,
                  )
                }
                Some(Opaque) => {
                  let new_td = typedef_of_typesig(
                    sig,
                    self.types.table,
                    self.types.resource_ids,
                    Some(self.iface.named_types),
                  )
                  match (new_td, slot) {
                    (Some(td), _) => self.push_type_slot(Some(td))
                    (None, Some(src_slot)) =>
                      self.push_aliased_type_slot(src_slot)
                    (None, None) => self.push_type_slot(None)
                  }
                }
                None => self.push_type_slot(None)
              }
            }
            _ => self.push_type_slot(None)
          }
        None => self.push_type_slot(None)
      }
    CoreExport(_, _) => self.push_type_slot(None)
  }

  if pending_known_sig is Some(signature) {
    self.set_known_type_sig(new_idx, signature)
  }
  if inherited_named_src is Some(src_idx) {
    if self.iface.named_types.get(src_idx) is Some(_) {
      self.iface.named_types.set(new_idx, 1)
    }
    if self.iface.import_named_types.get(src_idx) is Some(_) {
      self.iface.import_named_types.set(new_idx, 1)
    }
  }
  if target is Export(instance_idx, _) &&
    self.items.instances.get(instance_idx) is Some(entry) {
    match entry.interface_role {
      Import => {
        self.iface.named_types.set(new_idx, 1)
        self.iface.import_named_types.set(new_idx, 1)
      }
      Export => self.iface.named_types.set(new_idx, 1)
      Local => ()
    }
  }
}

///|
fn ComponentScope::lookup_instance_export_ext(
  self : ComponentScope,
  instance_idx : Int32,
  name : String,
) -> ExternSig? {
  self.items.instances.get(instance_idx).bind(inst => inst.exports.get(name))
}

///|
fn ComponentScope::alias_value_target(
  self : ComponentScope,
  target : @component.AliasTarget,
) -> (TypeSig?, Int32) {
  match target {
    Outer(0, idx) =>
      (
        self.values.types.get(idx).bind(v => v),
        self.values.eq_groups
        .get(idx)
        .unwrap_or_else(() => self.alloc_value_eq_id()),
      )
    Export(instance_idx, name) => {
      let (sig, existing_eq) = match
        self.lookup_instance_export_ext(instance_idx, name) {
        Some(Value(sig~, eq_id~)) => (sig, eq_id)
        _ => (None, None)
      }
      let eq_id = match existing_eq {
        Some(id) => id
        None =>
          match self.values.instance_export_eq_ids.get((instance_idx, name)) {
            Some(cached) => cached
            None => {
              let fresh = self.alloc_value_eq_id()
              self.values.instance_export_eq_ids.set(
                (instance_idx, name),
                fresh,
              )
              fresh
            }
          }
      }
      (sig, eq_id)
    }
    _ => (None, self.alloc_value_eq_id())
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
      let (new_slot, new_sig) = match a.target {
        Outer(0, idx) =>
          (
            self.items.func_slots.get(idx).bind(v => v),
            self.items.func_sig_shapes.get(idx).bind(v => v),
          )
        Export(instance_idx, name) =>
          match self.lookup_instance_export_ext(instance_idx, name) {
            Some(Func(sig)) => (None, sig)
            _ => (None, None)
          }
        _ => (None, None)
      }
      self.items.func_slots.push(new_slot)
      self.items.func_sig_shapes.push(new_sig)
    }
    Value => {
      let (val_sig, eq_id) = self.alias_value_target(a.target)
      self.values.types.push(val_sig)
      self.values.eq_groups.push(eq_id)
    }
    Instance => {
      let entry = match a.target {
        Outer(0, idx) =>
          self.items.instances
          .get(idx)
          .unwrap_or_else(InstanceIndexEntry::unknown)
        Export(instance_idx, name) =>
          match self.items.instances.get(instance_idx) {
            Some(parent) =>
              match parent.exports.get(name) {
                Some(Instance(nested)) => {
                  let role = match
                    (parent.interface_role, nested.interface_role) {
                    (Import, _) => Import
                    (Export, _) => Export
                    (Local, sub_role) => sub_role
                  }
                  { ..nested, interface_role: role, }
                }
                _ =>
                  {
                    ..InstanceIndexEntry::unknown(),
                    interface_role: parent.interface_role,
                  }
              }
            None => InstanceIndexEntry::unknown()
          }
        _ => InstanceIndexEntry::unknown()
      }
      self.items.instances.push(entry)
    }
    Component => {
      let entry = match a.target {
        Outer(0, idx) =>
          self.items.components
          .get(idx)
          .unwrap_or_else(() => ComponentIndexEntry::unknown(1))
        Outer(ct, idx) if ct >= 1 =>
          outer_component_of_alias(self.outers.components, ct, idx)
        Export(instance_idx, name) =>
          match self.lookup_instance_export_ext(instance_idx, name) {
            Some(Component(comp)) => comp
            _ => ComponentIndexEntry::unknown(1)
          }
        _ => ComponentIndexEntry::unknown(1)
      }
      self.items.components.push(entry)
    }
    Core(0x11) => {
      let mod_entry = match a.target {
        Outer(0, idx) =>
          self.core.modules
          .get(idx)
          .unwrap_or_else(CoreModuleIndexEntry::unknown)
        Outer(ct, idx) if ct >= 1 =>
          outer_core_module_of_alias(self.outers.core_modules, ct, idx)
        Export(instance_idx, name) =>
          match self.lookup_instance_export_ext(instance_idx, name) {
            Some(CoreModule(m)) => m
            _ => CoreModuleIndexEntry::unknown()
          }
        _ => CoreModuleIndexEntry::unknown()
      }
      self.core.modules.push(mod_entry)
    }
    Core(0x10) | Core(0x05) => {
      let signature = match a.target {
        Outer(0, index) => self.core.types[index]
        Outer(count, index) =>
          outer_core_type_of_alias(self.outers.core_types, count, index)
        _ => raise AliasTargetMismatch("core type")
      }
      self.core.types.push(signature)
    }
    Core(0x00) => {
      let core_ft = match a.target {
        CoreExport(core_instance_idx, name) =>
          match
            self.core.instances
            .get(core_instance_idx)
            .bind(entry => entry.export_types)
            .bind(map => map.get(name)) {
            Some(Func(ft)) => Some(ft)
            _ => None
          }
        _ => None
      }
      self.core.func_types.push(core_ft)
    }
    Core(0x01) => {
      let core_tt = match a.target {
        CoreExport(core_instance_idx, name) =>
          match
            self.core.instances
            .get(core_instance_idx)
            .bind(entry => entry.export_types)
            .bind(map => map.get(name)) {
            Some(Table(tt)) => Some(tt)
            _ => None
          }
        _ => None
      }
      self.core.table_types.push(core_tt)
    }
    Core(0x02) => {
      let core_mt = match a.target {
        CoreExport(core_instance_idx, name) =>
          match
            self.core.instances
            .get(core_instance_idx)
            .bind(entry => entry.export_types)
            .bind(map => map.get(name)) {
            Some(Memory(mt)) => Some(mt)
            _ => None
          }
        _ => None
      }
      self.core.memory_types.push(core_mt)
    }
    Core(0x03) => {
      let core_gt = match a.target {
        CoreExport(core_instance_idx, name) =>
          match
            self.core.instances
            .get(core_instance_idx)
            .bind(entry => entry.export_types)
            .bind(map => map.get(name)) {
            Some(Global(gt)) => Some(gt)
            _ => None
          }
        _ => None
      }
      self.core.global_types.push(core_gt)
    }
    Core(0x04) => {
      let core_tag = match a.target {
        CoreExport(core_instance_idx, name) =>
          match
            self.core.instances
            .get(core_instance_idx)
            .bind(entry => entry.export_types)
            .bind(map => map.get(name)) {
            Some(Tag(te)) => Some(te)
            _ => None
          }
        _ => None
      }
      self.core.tag_types.push(core_tag)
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
