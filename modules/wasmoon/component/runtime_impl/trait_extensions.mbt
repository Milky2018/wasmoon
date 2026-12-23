///|
pub extend AsyncState with Debug::{to_repr}

///|
pub extend ComponentExtern with Show::{to_string, output}

///|
pub extend ComponentFunc with Debug::{to_repr}

///|
pub extend ComponentFunc with Show::{to_string, output}

///|
pub extend ComponentInvocationPoll with Debug::{to_repr}

///|
pub extend ComponentValue with Debug::{to_repr}

///|
pub extend ComponentValue with Eq::{not_equal, equal}

///|
pub extend ComponentValue with Show::{to_string, output}

///|
pub extend CoreInstance with Show::{to_string, output}

///|
pub extend HostByteStreamRead with Debug::{to_repr}

///|
pub extend HostFutureValuePoll with Debug::{to_repr}

///|
pub extend HostValueStreamPoll with Debug::{to_repr}

///|
pub extend ResourceHandle with Debug::{to_repr}

///|
pub extend ResourceTable with Debug::{to_repr}

///|
pub extend StreamEndpoint with Debug::{to_repr}

///|
pub extend StreamTable with Debug::{to_repr}
