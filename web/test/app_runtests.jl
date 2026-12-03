# Keep each fixture's globals isolated while sharing one package load.
module ChangelogTests
include("changelog.jl")
end

module AsyncContractTests
include("async_contract.jl")
end

module MountedRouteTests
include("routes.jl")
end
