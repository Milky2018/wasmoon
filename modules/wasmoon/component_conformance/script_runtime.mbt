///|
/// Only store-independent module definitions and nominal resource types are
/// reflected into later component instances, as in the upstream WAST runner.
priv struct ScriptHost {
  linker : @runtime_impl.ComponentLinker
  runtime : @runtime_impl.HostRuntimeState
  resource_types : Map[(Int32, Int32), @component_types.TypeDef?]
}

///|
priv struct ComponentScriptRuntime {
  engine : @core_jit.Engine
  formbt : Bool
  component_implements : Bool
  features : @core_validator.WasmFeatures
  linkers : Map[Int32, @runtime_impl.ComponentLinker]
  definitions : Map[String, @component_types.Component]
  instances : Map[String, @runtime_impl.ComponentInstance]
  resource_origins : Map[(Int32, Int32), (Int32, Int32)]
}

///|
fn ComponentScriptRuntime::ComponentScriptRuntime(
  engine : @core_jit.Engine,
  formbt~ : Bool = false,
  component_implements~ : Bool = true,
  features~ : @core_validator.WasmFeatures = WasmFeatures(),
) -> ComponentScriptRuntime {
  {
    engine,
    formbt,
    component_implements,
    features,
    linkers: Map([]),
    definitions: Map([]),
    instances: Map([]),
    resource_origins: Map([]),
  }
}

///|
fn ComponentScriptRuntime::close(self : ComponentScriptRuntime) -> Unit {
  for (_, linker) in self.linkers {
    linker.close()
  }
  self.linkers.clear()
  self.instances.clear()
  self.definitions.clear()
  self.resource_origins.clear()
}

///|
/// Each top-level component owns its Store, as in the upstream WAST host.
/// Reflected imports contain only store-independent modules and resource types.
/// Keep named aliases and the current instance alive; release superseded Stores.
fn ComponentScriptRuntime::release_unreferenced(
  self : ComponentScriptRuntime,
  current : @runtime_impl.ComponentInstance?,
) -> Unit {
  let live : Map[Int32, Bool] = Map([])
  for (_, instance) in self.instances {
    live.set(instance.resource_table.id, true)
  }
  if current is Some(instance) {
    live.set(instance.resource_table.id, true)
  }
  let retired : Array[Int32] = []
  for (id, linker) in self.linkers {
    if !live.contains(id) {
      linker.close()
      retired.push(id)
    }
  }
  for id in retired {
    self.linkers.remove(id)
  }
}

///|
fn ComponentScriptRuntime::reflect_instance(
  self : ComponentScriptRuntime,
  host : ScriptHost,
  name : String,
  source : @runtime_impl.ComponentInstance,
) -> @runtime_impl.ComponentInstance {
  let exports : Map[String, @runtime_impl.ComponentExtern] = Map([])
  for (export_name, value) in source.exports {
    match value {
      CoreModule(_) | BinaryCoreModule(_) => exports.set(export_name, value)
      Type(Some(ResourceType(id, _, _, _))) => {
        let source_key = (source.resource_table.id, id)
        let origin = self.resource_origins.get(source_key).unwrap_or(source_key)
        let reflected = match host.resource_types.get(origin) {
          Some(ty) => ty
          None => {
            let ty = host.linker.new_host_resource_type()
            host.resource_types.set(origin, ty)
            ty
          }
        }
        exports.set(export_name, Type(reflected))
      }
      _ => ()
    }
  }
  make_instance(name, host.linker.get_store(), exports, host.runtime)
}

///|
fn ComponentScriptRuntime::instantiate(
  self : ComponentScriptRuntime,
  name : String,
  component : @component_types.Component,
) -> Result[@runtime_impl.ComponentInstance, String] {
  let host = create_script_host(self.engine, formbt=self.formbt) catch {
    error => return Err(error.to_string())
  }
  let linker = host.linker
  for (definition_name, definition) in self.definitions {
    if component_import_evidence(
        definition,
        component_implements=self.component_implements,
        features=self.features,
      )
      is Ok(validated) {
      try! linker.add_component(strip_identifier(definition_name), validated)
    }
  }
  for (instance_name, instance) in self.instances {
    let import_name = strip_identifier(instance_name)
    let reflected = self.reflect_instance(host, import_name, instance)
    try! linker.add_instance(import_name, reflected)
  }
  match
    instantiate_component(
      linker,
      name,
      component,
      component_implements=self.component_implements,
      features=self.features,
    ) {
    Ok(instance) => {
      self.linkers.set(instance.resource_table.id, linker)
      for (origin, ty) in host.resource_types {
        if ty is Some(ResourceType(id, _, _, _)) {
          self.resource_origins.set((instance.resource_table.id, id), origin)
        }
      }
      Ok(instance)
    }
    Err(error) => {
      linker.close()
      Err(error)
    }
  }
}
