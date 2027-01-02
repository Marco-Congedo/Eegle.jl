module Preprocessing

using StatsBase
using Statistics
using LinearAlgebra
using DSP
using PosDefManifold

import DSP:resample
import StatsBase.standardize

import Eegle

# Module REPL text colors
const titleFont     = "\x1b[95m"
const separatorFont = "\x1b[35m"
const defaultFont   = "\x1b[0m"
const greyFont      = "\x1b[90m"

export
    standardize,
    resample,
    removeChannels,
    removeSamples,
    embedLags

"""
```julia
function standardize(X::AbstractArray{T}; 
    robust::Bool = false,
    prop::Real = 0.2) 
where T<:Real
```
Standardize the whole ``T×N`` EEG recording `X`, where ``T`` and ``N`` denotes the number of samples and channels (sensors), respectively, using: 
- the arithmetic mean and standard deviation of all data in `X` if `robust` is false (default),
- the Winsorized (trimmed) mean and standard deviation of all data in `X` if `robust` is true.

The trimmed statistics are computed excluding the `prop` proportion of data at both sides (default=0.2),
thus, `prop` is used only if `robust` is true.

**Example**
```julia
using Eegle # or using Eegle.Preprocessing

X = randn(1024, 19) # 1024 samples, 19 sensors

stX = standardize(X)

stX = standardize(X; robust=true, prop=0.1)
```
"""
function standardize(X::AbstractArray{T}; 
            robust::Bool = false, 
            prop::Real=0.20) where T<:Real
    vec=X[:]
    if robust
        μ = mean(winsor(vec; prop=prop))
        σ = √trimvar(vec; prop=prop)
    else
        μ = mean(vec)
        σ = std(vec; mean=μ)
    end

    return  (X.-μ)./σ
end

"""
```julia
function resample(  X::AbstractMatrix{T},
                    sr::S,
                    rate::Union{T, S, Rational};
    Nϕ::Integer = 32,
    rel_bw::Float64 = 1.0,
    attenuation::Int = 60,
    stim::Union{Vector{S}, Nothing} = nothing) 
where {T<:Real, S<:Int}
```
Resampling of an EEG data matrix using the polyphase FIR filter with Kaiser window filter taps,  
as per the [resample](https://docs.juliadsp.org/stable/filters/#DSP.Filters.resample) method in DSP.jl.

**Arguments**
- `X`: the ``T×N`` EEG matrix, where ``T`` and ``N`` denotes the number of samples and channels (sensors), respectively
- `sr`: the original sampling rate of `X`
- `rate`: the resampled data will have sampling rate `sr` * `rate`.

**Optional Keyword Arguments**
- `Nϕ`, `rel_bw` and `attenuation`: see [resample](https://docs.juliadsp.org/stable/filters/#DSP.Filters.resample)
- `stim`: a [stimulation vector](@ref). If it is passed, it will be resampled so as to match the resampling of `X` as precisely as possible. `stim` must be a vector of ``T`` integers.

!!! tip "Resampling of trials"
    If you need to work with individual trials (or epochs), do not resample trials individually; rather, resample the whole EEG recording and then
    extract the trials — see [`Eegle.ERPs.trials`](@ref). Function [`Eegle.InOut.readNY`](@ref) allows to read data, do resampling and extract trials at once.

!!! warning "Downsampling"
    Downsampling must always be preceeded by low-pass filtering to ensure the suppression of energy above the Nyquist frequency (``s/2``),
    where ``s`` is the new sampling rate after downsampling. The cut-off frequency for the filter is usually taken as ``s/3`` and a sharp filter is used (see examples). 
    This applies also if you wish to apply downsampling by decimation — see the examples for decimating in [remove](https://marco-congedo.github.io/PosDefManifold.jl/stable/linearAlgebra/#PosDefManifold.remove) 
    and [`removeSamples`](@ref).

**Return** the resampled data matrix.   

**Examples**
```julia
using Eegle # or using Eegle.Preprocessing

sr = 512
X = randn(sr*10, 19)

# to downsample by a factor 4, low-pass filter at s/3 = sr/(4*3) Hz 
Z = filtfilt(X, sr, Bandpass(1, sr/(4*3)); designMethod = Butterworth(8))
Y = resample(Z, sr, 1//4) # 1//4 is Julia rational number 1/4

# upsample by a factor 2, i.e., double the sampling rate
Y = resample(X, sr, 2) 

# upsample to 128 samples per second
sr = 100
X = randn(sr*10, 19)
Y = resample(X, sr, 128/sr) 
```
"""
function resample(X::AbstractMatrix{T},
                  sr::S,
                  rate::Union{T, S, Rational};
                Nϕ::Integer = 32,
                rel_bw::T = 1.0,
                attenuation::S = 60,
                stim::Union{Vector{S}, Nothing} = nothing) where {T<:Real, S<:Int}


    if rate≈1 
        return isnothing(stim) ? X : (X, stim) 
    end
    newsr = round(Int, sr*rate)

    # This may be necessary: must be tested with rate a real number
    # sr*rate-newsr≠0 && throw(ArgumentError("resample function: sr*rate must be an integer"))

    # resample data
    ne = size(X, 2) # of electrodes
    h = (rate isa Int || rate isa Rational) ?   DSP.resample_filter(rate, rel_bw, attenuation) :
                                                DSP.resample_filter(rate, Nϕ, rel_bw, attenuation)
                                                    
    # first see how long will be the resampled data
    x = DSP.resample(X[:, 1], rate, h)
    t = length(x)
    Y = Matrix{eltype(X)}(undef, t, ne)
    Y[:, 1] = x
    for i=2:ne
        Y[:, i] = DSP.resample(X[:, i], rate, h)
    end

    # resample stimulation channel
    if !isnothing(stim)
        newstim = zeros(Int, t) 
        for i = 1:length(stim)
            if stim[i]≠0
                newsample = clamp(round(Int, i/sr*newsr), 1, t)
                newstim[newsample] = stim[i]
            end
        end
    end
    return isnothing(stim) ? Y : (Y, newstim)

end



"""
```julia
function removeChannels(X::AbstractMatrix{T}, 
                        what::Union{Int, Vector{S}},
                        sensors::Vector{String}) 
where {T<:Real, S<:Int}

```
Remove one or more channels, i.e., columns, from the ``T×N`` EEG recording `X`, 
where ``T`` and ``N`` denotes the number of samples and channels (sensors), respectively,
and remove the corresponding elements from `sensors`, the provided associated vector of ``N`` sensor labels.

For the use of [kwarg](@ref "Acronyms") `what`, see method [remove](https://marco-congedo.github.io/PosDefManifold.jl/stable/linearAlgebra/#PosDefManifold.remove), which can be used instead of this function
if you do not need to remove channels from a sensor labels vector.

Return the 3-tuple (`newX`, `s`, `ne`), where `newX` is the new EEG recording, `s` is the new sensor labels vector and
`ne` is the new number of channels (sensors) in `newX`.

**See Also** [`Eegle.InOut.readSensors`](@ref)

**Examples**
```julia
using Eegle # or using Eegle.Preprocessing

X = randn(128, 7)
sensors = ["F7", "F8", "C3", "Cz", "C4", "P7", "P8"]

# remove second channel
X_, sensors_, ne = removeChannels(X, 2, sensors)

# remove the first five channels
X_, sensors_, ne = removeChannels(X, collect(1:5), sensors)

# remove the channel labeled as "Cz" in `sensors`
X_, sensors_, ne = removeChannels(X, findfirst(x->x=="Cz", sensors), sensors)

# remove the channels labeled as "C3", "Cz", and "C4" in `sensors`
X_, sensors_, ne = removeChannels(X, findall(x->x∈("Cz", "C3", "C4"), sensors), sensors)

# keep only channels labeled as "C3", "Cz", and "C4" in `sensors`
X_, sensors_, ne = removeChannels(X, findall(x->x∉("Cz", "C3", "C4"), sensors), sensors)
```
"""
function removeChannels(X::AbstractMatrix{T}, what::Union{Int, Vector{S}},
                       sensors::Vector{String}) where {T<:Real, S<:Int}
    di = findfirst(length(sensors).==(size(X)))
    X = PosDefManifold.remove(X, what; dims=di)
    return X, PosDefManifold.remove(sensors, what), size(X, di)
end


"""
```julia
function removeSamples( X::AbstractMatrix{T}, 
                        what::Union{Int, Vector{S}},
                        stim::Vector{S}) 
where {T<:Real, S<:Int}

```
Remove one or more samples, i.e., rows, from the ``T×N`` EEG recording `X`, 
where ``T`` and ``N`` denotes the number of samples and channels (sensors), respectively,
and remove the corresponding elements from `stim`, the associated [stimulation vector](@ref).

For the use of [kwarg](@ref "Acronyms") `what`, see method [remove](https://marco-congedo.github.io/PosDefManifold.jl/stable/linearAlgebra/#PosDefManifold.remove), 
which can be used instead of this function if you do not need to remove tags from a stimulation vector.

Print a warning if elements in `what` correspond to non-zero tags in `stim`.

Return the 3-tuple (`newX`, `s`, `ne`), where `newX` is the new data, `s` is the new stimulation vector and
`ns` is the new number of samples in `newX`.

**Examples**
```julia
using Eegle

sr, ne = 256, 7
X = randn(sr, ne)
stim = rand(0:3, sr)

# remove second sample
X_, stim_, ns = removeSamples(X, 2, stim)

# remove the first 128 samples
X_, stim_, ns = removeSamples(X, collect(1:128), stim)

# remove every other sample (decimation by a factor of 2)
X_, stim_, ns = removeSamples(X, collect(1:2:length(stim)), stim)

# NB: before decimating the data must be low-pass filtered,
# see the documentation of `resample`
```
"""
function removeSamples(X::AbstractMatrix{T}, what::Union{Int, Vector{S}},
                       stim::Vector{S}) where {T<:Real, S<:Int}
    di = findfirst(length(stim).==(size(X)))
    X = Eegle.PosDefManifold.remove(X, what; dims=di)
    if what isa Int
        stim[what]==0 || @warn "Eegle.Preprocessing, `removeSample` function: tag at position $(what) with value $(stim[what]) has been removed"
    else
        positions = [i for i∈what if stim[i]≠0]
        tags = [stim[i] for i∈what if stim[i]≠0]
        isempty(positions) || @warn "Eegle.Preprocessing, `removeSample` function: tags have been removed" positions tags
    end
    return X, Eegle.PosDefManifold.remove(stim, what), size(X, di)
end

"""
```julia
function embedLags( X::AbstractMatrix{T},
                    lags::Union{Int, AbstractVector{<:Integer}} = 0)
where T<:Real
```
Lag embedding (or delay embedding) is a technique to augment the data. Second-order statistics of the augmented data,
that is, covariance or cross-spectral matrices,
hold information not only of volume conduction and instantaneous connectivity, but also of lagged connectivity.
These matrices can be used, for instance, in blind source separation
and Riemannian classification — see for example [Carrara2024ACM](@cite).

Lag embedding is employed in chaos theory for studying
dynamical systems by means of
[recurrence analysis](https://github.com/JuliaDynamics/RecurrenceAnalysis.jl) — see package
[DelayEmbeddings.jl](https://github.com/JuliaDynamics/DelayEmbeddings.jl) for advanced
delay embedding techniques.

If `lags` = 0 (default), or `lags` is an empty vector or a vector holding only zeros, return `X` (no lag embedding).

**Arguments**

- `X`: the ``T \\times N`` data matrix, where ``T`` is the number of samples and ``N`` the number of channels (sensors).
- `lags`: either an integer ``L \\geq 0``, which is equivalent to the vector `1:L`,
  or a vector of integers ``\\geq 0``. In the latter case, zeros are eliminated
  (the unlagged data is always the first partition), duplicates are removed and
  the lags are sorted in increasing order; ``L`` is then the number of remaining lags.
  The input vector is not modified.

!!! warning
    The largest lag must be smaller than ``T/2``. An `ArgumentError` is thrown if this is not the case
    or if any lag is negative.

**Description**

Given the ``T \\times N`` EEG recording `X` and a set of ``L`` lags ``\\{l_1, \\ldots, l_L\\}``,
with ``0 < l_1 < \\cdots < l_L``, the ``(T+l_L) \\times N(L+1)`` lag-embedded data matrix is

```math
X_{\\text{lags}} = \\left[
X_0 \\;\\; X_{l_1} \\;\\; \\cdots \\;\\; X_{l_L}
\\right].
```

It comprises ``L+1`` partitions: the unlagged one, ``X_0``, and one for each of the ``L`` lags.
Notice that ``L`` is the number of lags, whereas ``l_L`` is the largest lag.
For each ``l \\in \\{0, l_1, \\ldots, l_L\\}``, the ``(T+l_L) \\times N`` partition ``X_l`` is defined as

```math
X_l = \\left[
\\begin{matrix}
\\mathbf{0}_{l \\times N} \\\\
X \\\\
\\mathbf{0}_{(l_L - l) \\times N}
\\end{matrix}
\\right],
```

where ``\\mathbf{0}_{l \\times N}`` and ``\\mathbf{0}_{(l_L - l) \\times N}`` are matrices of zeros
of dimension ``l \\times N`` and ``(l_L - l) \\times N``, respectively.

Notice that there are no zeros prepended to the first partition and no zeros appended to the last partition.
Notice also that every partition holds all ``T`` samples of `X`, thus no sample is lost.

**Second-order properties**

Let ``l_0 = 0``. Since no sample is lost, for ``i, j = 0, \\ldots, L``, the ``N \\times N`` block ``(i, j)``
of ``X_{\\text{lags}}^T X_{\\text{lags}}`` depends on the lags only through the difference ``l_i - l_j``.
As a consequence:

- all diagonal blocks are identical and equal to ``X^T X``;
- if the lags are uniformly spaced, that is, ``l_i = i \\tau``, the matrix is block-Toeplitz [Carrara2024Thesis](@cite).

If the columns of `X` have zero mean, all diagonal blocks of
``C = \\frac{1}{T-1} X_{\\text{lags}}^T X_{\\text{lags}}`` are equal to the ``N \\times N`` covariance matrix of `X`.
Note that the divisor is ``T-1``. Standard covariance matrix functions divide by the number of rows of
``X_{\\text{lags}}`` minus one, that is, ``T+l_L-1``, which scales the matrix by ``(T-1)/(T+l_L-1)``.

**Return** the ``(T+l_L) \\times N(L+1)`` lag-embedded data matrix ``X_{\\text{lags}}``.

**Example**
```julia
using Eegle # or using Eegle.Preprocessing
using Statistics

X = randn(8, 2) # T=8 samples, N=2 channels

# L=3 lags (1, 2, 3), largest lag 3: 11×8 matrix [X_0 X_1 X_2 X_3]
elX = embedLags(X, 3)

# L=2 lags (1, 3), largest lag 3: 11×6 matrix [X_0 X_1 X_3]
elX = embedLags(X, [1, 3])

# check the diagonal blocks
Xc = X .- mean(X; dims=1)   # center the data (8×2)
Y = embedLags(Xc, [1, 3])   # 11×6
C = (Y' * Y) / (size(Xc, 1) - 1)   # 6×6
C[1:2, 1:2] ≈ C[3:4, 3:4] ≈ C[5:6, 5:6] ≈ cov(Xc) # true
```
"""
function embedLags(X::AbstractMatrix{T},
                   lags::Union{Int, AbstractVector{<:Int}} = 0) where T<:Real
    t, n = size(X)
    isempty(lags) && return X

    minimum(lags) ≥ 0 || throw(ArgumentError("Eegle.Preprocessing, `embedLags` function: all lags must be ≥ 0"))
    maximum(lags) < t/2 || throw(ArgumentError("Eegle.Preprocessing, `embedLags` function: the largest lag must be smaller than T/2 = $(t/2)"))

    # sorted copy of the strictly positive lags, without duplicates
    ls = lags isa Integer ? collect(1:lags) : sort!(unique!(filter(>(0), collect(lags))))
    isempty(ls) && return X

    Y = zeros(T, t + ls[end], n * (length(ls) + 1))
    for (k, l) in enumerate([0; ls])
        Y[l+1:l+t, (k-1)*n+1:k*n] = X
    end
    return Y
end


end # module


# useful code:

# of classes, 0 is no stimulation and is excluded
# z=length(unique(stim))-1

# vector with number of stim. for each class 1, 2, ...
# nTrials=counts(stim, z) # or: [count(x->x==i, stim) for i=1:z]
