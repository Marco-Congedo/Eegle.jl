module BCI

using Base.Threads: @threads
using LinearAlgebra: eigvecs, BLAS
using CovarianceEstimation
using Diagonalizations: SCM, LShrLW, NShrLW
using PosDefManifold
using PosDefManifoldML: PosDefManifoldML, transform!, Tikhonov, MLmodel, Pipeline, MDM
using DSP: DSP, ZeroPoleGain, Butterworth

using Eegle.InOut: EEG, readNY
using Eegle.Preprocessing: embedLags

import Eegle

include("tools/Tyler.jl")
using .Tyler  # relative import with dot     

# import to define a new method for crval
import PosDefManifoldML.crval

# Module REPL text colors
const titleFont     = "\x1b[95m"
const separatorFont = "\x1b[35m"
const defaultFont   = "\x1b[0m"
const greyFont      = "\x1b[90m"

export  covmat, 
        encode,
        crval

"""
```julia
(1) function covmat(X::AbstractMatrix{T}, τ::Int = 0;
        covtype = LShrLW,
        prototype::Union{AbstractMatrix, Nothing} = nothing,
        standardize::Bool = false,
        lags::Union{Int, AbstractVector{<:Integer}} = 0,
        useBLAS::Bool = true,
        threaded::Bool = true,
        reg::Symbol = :rmt,
        tol::Real = real(T)(1e-6),
        maxiter::Int = 200,
        verbose::Bool = false) 
    where T<:Union{Real, Complex}

(2)  function covmat(𝐗::AbstractVector{<:AbstractArray{T}};
        < same arguments as method (1) > ...)
```
Covariance matrix estimation(s) of: 
- (1) a single data matrix (e.g., a trial) `X`
- (2) a vector of ``K`` data matrices `𝐗`.

**Arguments**
- (1) `X`: ``N×T`` real data matrix, where ``N`` and ``T`` denotes the number of samples and channels, respectively
- (2) `𝐗`: a vector holding ``k`` such matrices.
- If `τ` is a positive number, the non-centered lagged (auto)covariance is computed. 
  In this case only the `prototype`, `standardize` and `threaded` keyword arguments here below apply.
  The default `τ` is 0. 

**Optional Keyword Arguments**
- `covtype`: covariance estimator (default = `LShrLW`):
    - `SCM` : non-centered sample covariance matrix (maximum likelihood)
    - `LShrLW` : linear shrinkage estimator of [LedoitWolf2004](@cite)
    - `NShrLW` : non-linear shrinkage estimator of [LedoitWolf2020](@cite)
    - `:Tyler`: Tyler's M-estimator [tyler1987](@cite)
    - `:nrTyler`: normalized regularized Tyler's M-Estimator [zhang2016automatic](@cite)
    - or any estimator from the [CovarianceEstimation.jl](https://github.com/mateuszbaran/CovarianceEstimation.jl) package.
- `prototype`: optional matrix to be stacked to the data matrix (or matrices) to form a super-trial — see *Appendix I* in [Congedo2017Review](@cite). Default = `nothing`
- `standardize`: if true, standardize the data matrix(ces) (global mean = 0 and global sd = 1 for each matrix) before estimating the covariance. Default = `false`
- `lags` : if a positive integer or a vector of integers, embed `lags` by calling the [`Eegle.Preprocessing.embedLags`](@ref) function. No lags are embedded by default.
- `useBLAS`: optimize the SCM covariance computations using BLAS. Default = `true`
- `threaded`: enable multi-threading across the ``k`` matrices. For (2) only. Default = `true`
- Only for M-estimators:
    - `tol`: the tolerance for the stopping criterion of the iterative algorithm (default = `1e-6`)
    - `maxiter`: the maximum number of iterations allowed (default = `200`)
    - `verbose`: if true, information about convergence is printed in the REPL (default = `false`).
- Only for the normalized regularized Tyler's M-Estimator. Default = `:rmt`:
    - `reg`: if it is `:rmt`, the random matrix theory shrinkage is used, otherwise the Ledoit and Wolf linear shrinkage is used.

**Return**

If `τ` > 0:
- (1): The covariance matrix estimation as a generic Julia `Matrix` object.
- (2): A vector of ``K`` covariance matrix estimations as a vector of generic Julia `Matrix` objects.

If `τ` = 0 (default):
- (1): The covariance matrix estimation as a Julia [Hermitian](https://docs.julialang.org/en/v1/stdlib/LinearAlgebra/#LinearAlgebra.Hermitian) matrix
- (2): A vector of ``K`` covariance matrix estimations as an [HermitianVector](https://marco-congedo.github.io/PosDefManifold.jl/stable/MainModule/#%E2%84%8DVector-type) type.

**Examples**
```julia
using Eegle # or using Eegle.BCI

# Method (1)

C = covmat(randn(128, 19)) # linear shrinkage estimator by default

C = covmat(randn(128, 19); covtype=SCM)

C = covmat(randn(128, 19); covtype=:Tyler)

C = covmat(randn(128, 19), 1) # lagged autocovariance matrix

# not to be confused with the covariance matrix of lag-embedded data:
C = covmat(randn(128, 19); covtype=SCM, lags = 1) 

# Suppose you want the SCM of the forward first-order differences.
# We can then use the standard `diff` Julia function:
C = covmat(diff(randn(128, 19); dims=1); covtype=SCM) 

# et cetera.

# Method (2)

𝐗 = [randn(128, 19) for k=1:10]

𝐂 = covmat(𝐗)

C = covmat(𝐗; covtype=SCM)

C = covmat(𝐗; covtype=:Tyler)

## using an example file in NY format provided with Eegle:
## read a P300 BCI session, extract the trials and
## compute the covariance matrices of all trials using 
## standard settings for P300 BCI data.
C = covmat(readNY(EXAMPLE_P300_1; bandPass=(1, 24), upperLimit=1.2).trials)
```    
"""
function covmat(X::AbstractMatrix{T}, τ::Int = 0;
                covtype = LShrLW,
                prototype::Union{AbstractMatrix, Nothing} = nothing,
                standardize::Bool = false,
                lags::Union{Int, AbstractVector{<:Integer}} = 0,
                useBLAS::Bool = true,
                threaded::Bool = true, # not used. included for homogeneity with the other method
                reg::Symbol = :rmt,
                tol::Real = real(T)(1e-6),
                maxiter::Int = 200,
                verbose::Bool = false) where T<:Union{Real, Complex}

    T<:Complex && covtype≠SCM && throw(ArgumentError("Eegle.BCI, function `covmat`: for complex data only `covtype=SCM` is supported"))
    0≤τ<(size(X, 1) ÷ 2) || throw(ArgumentError("Eegle.BCI, function `covmat`: argument τ must respect 0 ≤ τ < (size(X, 1) ÷ 2)"))

    transform = standardize ? Eegle.Preprocessing.standardize : identity

    if τ > 0
        Y = isnothing(prototype) ? transform(X) : [transform(X) prototype]
        return (X[1+τ:end, :]' * X[1:end-τ, :]) / (size(X,1) - τ)
    else
        if (covtype==SCM && useBLAS) # fast computations of the sample covariance matrix
            Y = isnothing(prototype) ? transform(embedLags(X, lags)) : [transform(embedLags(X, lags)) prototype]
            den = 1.0/size(Y, 1)
            if BLAS.get_num_threads()==1
                return size(Y, 2) < 64 ? ℍ(BLAS.gemm('T', 'N', Y, Y)*den) : ℍ((Y'*Y)*den)
            else # if BLAS is multithreded always use BLAS
                return ℍ(BLAS.gemm('T', 'N', Y, Y)*den)
            end
        elseif covtype == :Tyler
            return tme(embedLags(X, lags)'; tol, maxiter, verbose) # tme takes a wide matrix
        elseif covtype == :nrTyler
            return nrtme(embedLags(X, lags)'; reg, tol, maxiter, verbose) # nrtme takes a wide matrix
        else # any other estimator
            return ℍ(CovarianceEstimation.cov(covtype, isnothing(prototype) ? transform(embedLags(X, lags)) : 
                                                                            [transform(embedLags(X, lags)) prototype]))
        end
    end
end


function covmat(𝐗::AbstractVector{<:AbstractArray{T}}, τ::Int = 0; 
                covtype = LShrLW, 
                prototype::Union{AbstractMatrix, Nothing}=nothing, 
                standardize::Bool = false, 
                lags::Union{Int, AbstractVector{<:Integer}} = 0,
                useBLAS:: Bool = true,
                threaded::Bool = true, # for homogeneity with the other method
                reg::Symbol = :rmt,
                tol::Real = real(T)(1e-6),
                maxiter::Int = 200,
                verbose::Bool = false) where T<:Union{Real, Complex}

    T<:Complex && covtype≠SCM && throw(ArgumentError("Eegle.BCI, function `covmat`: for complex data only `covtype=SCM` is supported"))
    minhs = minimum(size(X, 1) ÷ 2 for X ∈ 𝐗) 
    0≤τ<minhs || throw(ArgumentError("Eegle.BCI, function `covmat`: argument τ must be non-negative and inferior to half the number of samples of the smallest of the matrices in `𝐗`"))

    𝐂 = PosDefManifold.HermitianVector(undef, length(𝐗))

    if threaded 
        @threads for i ∈ eachindex(𝐗) 
            𝐂[i] = covmat(𝐗[i], τ; covtype, prototype, standardize, lags, useBLAS, reg, tol, maxiter, verbose)
        end
    else
        @simd for i ∈ eachindex(𝐗) 
            @inbounds 𝐂[i] = covmat(𝐗[i], τ; covtype, prototype, standardize, lags, useBLAS, reg, tol, maxiter, verbose)
        end
    end

    return 𝐂
end


"""
```julia
function encode(o::EEG;
    paradigm::Symbol = o.paradigm,
    covtype = LShrLW,
    targetLabel::String = "target",
    overlapping::Bool = false,
    weights = :a,
    pcadim::Int = 8,
    standardize::Bool = false,
    lags::Union{Int, AbstractVector{<:Integer}} = 0,
    tikh :: Union{Real, Int} = 0,
    useBLAS :: Bool = true,
    threaded = true,
    reg::Symbol = :rmt,
    tol::Real = 1e-6,
    maxiter::Int = 200,
    verbose::Bool = false)
```
Encode all trials in an [`EEG`](@ref) data structure as covariance matrices according to a given BCI paradigm.
This is used in Riemannian geometry machine learning.
The supported BCI paradigms are *Motor Imagery (MI)*, *Event-Related Potentials (ERP)* and *P300*.
For details, see *Appendix I* in [Congedo2017Review](@cite).

**Arguments**
- `o`: an instance of the [`EEG`](@ref) data structure containing trials and metadata.

**Optional Keyword Arguments**
- `paradigm`: [BCI paradigm](https://fhmdmi.github.io/FIIBCIcorpus.jl/dev/documents/Terminology/#BCI-paradigm), either `:ERP`, `:P300`, or `:MI`. By default it is used the paradigm stored in `o`.
    - for `:ERP`, prototypes for all classes are stacked and covariance is computed on super-trials
    - for `:P300`, only the target class prototype is stacked
    - for `:MI`, no prototype is used; covariance is computed on the trial as it is.
- `covtype`, `standardize`, `lags`, `useBLAS`, `reg`, `tol`, `maxiter` and `verbose` — see [`Eegle.BCI.covmat`](@ref), to which they are passed.
- `targetLabel`: label of the target class (for P300 paradigm only). By default is "target", following the conventions of the FII BCI corpus.
- `overlapping`: for prototype mean ERP estimations (ERP/P300 only). Default = false:
    - if true, use multivariate regression
    - if false, use the arithmetic average — see [`mean`](@ref).
- `weights`: weights for prototype mean ERP estimations (ERP/P300 only). Default = `:a` — see [`mean`](@ref)
- `pcadim`: number of PCA components of the prototype. They replace the prototype (ERP/P300 paradigms only, default = 0, which does not apply PCA)
- `standardize`: standardize trials and prototype (global mean 0 and sd 1) before covariance estimation (default: false)
- `tikh`: Tikhonov regularization parameter (0, the default, does not apply regularization). It is applied after covariance estimation
- `threaded`: enable multi-threaded covariance estimations across trials (default: true). 

**Return**
A vector of ``k`` covariance matrix estimations as a [HermitianVector](https://marco-congedo.github.io/PosDefManifold.jl/stable/MainModule/#%E2%84%8DVector-type) type.

**Examples**
```julia
using Eegle # or using Eegle.BCI

# EXAMPLE_P300_1 is an example file provided by Eegle

o = readNY(EXAMPLE_P300_1; bandPass=(1, 24), upperLimit=1.2)

C = encode(o)
```
"""
function encode(o::EEG;
        paradigm::Symbol = o.paradigm,
        covtype = LShrLW,
        targetLabel::String = "target",
        overlapping::Bool = false,
        weights = :a,
        pcadim::Int = 8,
        standardize::Bool = false,
        lags::Union{Int, AbstractVector{<:Integer}} = 0,
        tikh :: Union{Real, Int} = 0,
        useBLAS :: Bool = true,
        threaded = true,
        reg::Symbol = :rmt,
        tol::Real = 1e-6,
        maxiter::Int = 200,
        verbose::Bool = false)

    isnothing(o.trials) && throw(ArgumentError("Eegle.BCI, function `encode`: The `EEG` structure given as first argument does not holds the trials. Make sure argument `classes` is not set to false when you read the EEG data in NY format using the `readNY` function"))

    paradigm ∉ (:ERP, :P300, :MI) && throw(ArgumentError("Eegle.BCI, function `encode`: The `paradigm` must be one of the following symbols: :ERP, :P300, :MI. If you did not pass this argument, it means the paradigm stored in the `o` EEG structure is not supported by `encode`"))

    args = (covtype=covtype, 
            standardize=standardize, 
            lags=lags,
            useBLAS=useBLAS, 
            threaded=threaded, 
            reg=reg, 
            tol=tol, 
            maxiter=maxiter, 
            verbose=verbose)

    if paradigm==:ERP
        # multivariate regression or arithmetic average ERP mean for ALL CLASSES with data-driven weights
        # multiplied by the square root of the # of target trials to recover the amplitude
        𝐘=Eegle.ERPs.mean(o.X, o.wl, o.mark; overlapping, weights)
        labels=sort(unique(o.stim))[2:end]
        for (l, Y) in enumerate(𝐘)
            # multiply mean by √#trials to recover the amplitude in the original unit
            𝐘[l]*=sqrt(count(x->x==labels[l], o.stim))
            standardize && (𝐘[l] = Eegle.Preprocessing.standardize(𝐘[l]))
            if 0<pcadim<o.ne
                𝐘[l]=𝐘[l]*eigvecs(CovarianceEstimation.cov(SimpleCovariance(), 𝐘[l]))[:, o.ne-pcadim+1:o.ne] # PCA to keep only certain components
            end
        end

        Y=hcat(𝐘...) # stack horizontally all class ERP means
        
        return tikh≈0 ? covmat(o.trials; prototype=Y, args...) : 
                PosDefManifoldML.transform!(covmat(o.trials; prototype=Y, args...), Tikhonov(tikh; threaded))
                
    elseif paradigm==:P300

        # get indeces for target class labels
        TargetIndex = findfirst(isequal(lowercase(targetLabel)), lowercase.(o.clabels)) 
        isnothing(TargetIndex) && throw(ArgumentError("Eegle.BCI, function `encode`: target label '$targetLabel' for P300 encoding not found among the class labels of the EEG structure o."))

        # multivariate regression or arithmetic average TARGET ERP mean with data-driven weights
        # multiplied by the square root of the # of target trials to recover the amplitude
        Y=Eegle.ERPs.mean(o.X, o.wl, o.mark; overlapping, weights)[TargetIndex]*sqrt(count(x->x==TargetIndex, o.stim))
        standardize && (Y = Eegle.Preprocessing.standardize(Y))
        if 0<pcadim<o.ne
            Y=Y*eigvecs(CovarianceEstimation.cov(CovarianceEstimation.SimpleCovariance(), Y))[:, o.ne-pcadim+1:o.ne] # PCA to keep only certain components
        end
        
        return tikh≈0 ? covmat(o.trials; prototype=Y, args...) : 
                PosDefManifoldML.transform!(covmat(o.trials; prototype=Y, args...), Tikhonov(tikh; threaded))

    elseif paradigm==:MI

        return tikh≈0 ? covmat(o.trials; args...) :
                PosDefManifoldML.transform!(covmat(o.trials; args...), Tikhonov(tikh; threaded))

    else
        throw(ArgumentError("Eegle.BCI, function `encode`: only the :ERP, :P300 and :MI BCI paradigm are supported"))
    end
end


"""
```julia
function crval( filename    :: AbstractString, 
                model       :: MLmodel = MDM(Fisher);
        # Arguments passed to both encode and crval
        verbose     :: Bool = true,
        threaded    :: Bool = true,
        # Arguments passed to readNY
        toFloat64   :: Bool = true,
        bandStop    :: Tuple = (),
        bandPass    :: Tuple = (),
        bsDesign    :: DSP.ZeroPoleGain = Butterworth(8),
        bpDesign    :: DSP.ZeroPoleGain = Butterworth(4),
        rate        :: Union{Real, Rational, Int} = 1,
        upperLimit  :: Union{Real, Int} = 0,
        classes     :: Union{Bool, Vector{String}} = true, 
        stdClass    :: Bool = true, 
        # Arguments passed to encode
        covtype = LShrLW,
        targetLabel :: String = "target",
        overlapping :: Bool = false,
        weights = :a,
        pcadim      :: Int = 8,
        standardize :: Bool = false,
        lags        :: Union{Int, AbstractVector{<:Integer}} = 0,
        tikh        :: Union{Real, Int} = 0,
        useBLAS     :: Bool = true,
        reg         :: Symbol = :rmt,
        tol         :: Real = 1e-6,
        maxiter     :: Int = 200,
        # Arguments passed to crval
        pipeline    :: Union{Pipeline, Nothing} = nothing,
        nFolds      :: Int = 8,
        seed        :: Int = 0,
        scoring     :: Symbol = :b,
        hypTest     :: Union{Symbol, Nothing} = :Bayle,
        outModels   :: Bool = false,
        fitArgs...)
```

**Tutorials**

[Tutorial ML 1](@ref), [Tutorial ML 2](@ref)

Perform cross-validations of a BCI [session](https://fhmdmi.github.io/FIIBCIcorpus.jl/dev/documents/Terminology/#session) stored in [NY format](https://fhmdmi.github.io/FIIBCIcorpus.jl/dev/documents/NY%20format/). 

This function runs in sequence the following three functions:

1. [`Eegle.InOut.readNY`](@ref)
2. [`encode`](@ref) (in this module)
3. [crval](https://marco-congedo.github.io/PosDefManifoldML.jl/stable/cv/#PosDefManifoldML.crval) (in *PosDefManifoldML.jl*)

**Arguments**

- `filename`: the complete path of either the *.npz* or the *.yml* file of the [session](https://fhmdmi.github.io/FIIBCIcorpus.jl/dev/documents/Terminology/#session) to be used
- `model` : any classifier of type [MLmodel](https://marco-congedo.github.io/PosDefManifoldML.jl/stable/MainModule/#MLmodel). Default: the default [MDM](https://marco-congedo.github.io/PosDefManifoldML.jl/stable/mdm/#PosDefManifoldML.MDM) classifier.

!!! note "BCI paradigm"
    The [BCI paradigm](https://fhmdmi.github.io/FIIBCIcorpus.jl/dev/documents/Terminology/#BCI-paradigm) is assumed to be the one stored in the metadata of file `filename` (either `:ERP`, `:P300`, or `:MI`)

**Optional Keyword Arguments**

A reminder only is given here. For details, see the function each [kwarg](@ref "Acronyms") is passed to.

- The following kwargs are passed to [`Eegle.InOut.readNY`](@ref) for reading and pre-processing the data: 
    - `toFloat64`: conversion of data to `Float64`
    - `bandStop`, `bandPass`, `bsDesign`, `bpDesign`: filter settings
    - `rate`: resampling
    - `upperLimit`: artifact rejection
    - `classes`: classes of the trials to be read from the file. Default: all available classes
    - `stdClass`: standardization of class labels according to **Eegle**'s conventions
- the following kwargs are passed to [`encode`](@ref) to encode the trials as covariance matrices: 
    - `covtype`: type of covariance matrix estimation 
    - `targetLabel`: label of the *target* class (for the P300 paradigm only). Default: `target` 
    - `overlapping`: type of mean *target* ERP estimator used as a prototype (ERP and P300 only)
    - `weights`: adaptive weighted mean *target* ERP estimation (ERP and P300 only)
    - `pcadim`: dimensionality reduction of the prototype by [PCA](@ref "Acronyms") (ERP and P300 only)
    - `standardize`: standardization the trials before estimating the covariance matrices
    - `lags`: lags embedding
    - `tikh`: Tikhonov regularization of the covariance matrices
    - `useBLAS`: use BLAS for computing the [SCM](@ref "Acronyms") covariance estimator
    - `reg`: , `tol`, `maxiter`, `verbose`: options for covariance M-Estimators.
- the following kwargs are passed to [crval](https://marco-congedo.github.io/PosDefManifoldML.jl/stable/cv/#PosDefManifoldML.crval): 
    - `pipeline`: pre-conditioners for hastening the computations
    - `nFolds`: number of cross-validation stratified folds
    - `scoring`: performance index to be computed
    - `seed`: generation of the folds
    - `hypTest`: statistical test of the performance against the chance level
    - `outModels`: modulation of the output
    - `fitArgs...`: additional arguments handed to the `fit` function of the `model`.
- the following are passed to both `encode` and `crval`:
    - `verbose`: print informations about some computations
    - `threaded`: run the functions in multithreaded mode (in `crval` it is named with unicode character ⏩).

!!! tip "`fitArgs...`"
    Function `crval` hands any additional kwargs to the `fit` function of the `model`. See [crval](https://marco-congedo.github.io/PosDefManifoldML.jl/stable/cv/#PosDefManifoldML.crval) for details.
    If you pass an invalid arguments, an error will be raised.

!!! warning "`classes`"
    It is good practice to inform the `classes` argument when comparing the performance obtained running this function across several different sessions.
    Only this ensures that the performance estimated on the same classes is considered in all sessions.

**Return**

If `outModels` is false (default), a [CVres](https://marco-congedo.github.io/PosDefManifoldML.jl/stable/cv/#PosDefManifoldML.CVres) structure 
with the results of the cross-validation, otherwise a 2-tuple holding this `CVres` structure and a vector of the `nFolds` models fitted for each fold
(of type [MLmodel](https://marco-congedo.github.io/PosDefManifoldML.jl/stable/MainModule/#MLmodel)).

**Examples**

```julia
using Eegle

# Using the example files provided by Eegle.
# Averege accuracy is reported in square brackets

# a) P300 data: standard pipeline (MDM classifier)
crval(EXAMPLE_P300_1; bandPass = (1, 24)) # [0.72]

# a) with a random shuffling to generate different folds
crval(EXAMPLE_P300_1; bandPass = (1, 24), seed = 1234) # [0.694]

## b) with artifact rejection
args = (bandPass = (1, 24), upperLimit = 1)
crval(EXAMPLE_P300_1; args...) # [0.726]

## b) using a 5-fold cross-validation (instead of 8-fold default)
crval(EXAMPLE_P300_1, MDM(); nFolds=5, args...) # [0.727]

## b) using the Log-Euclidean metric for the MDM classifier
crval(EXAMPLE_P300_1, MDM(logEuclidean); args...) # [0.693]

## b) with artifact rejection and pre-conditioning
pipeline = @→ Recenter(; eVar=0.999) → Compress → Shrink(Fisher)
crval(EXAMPLE_P300_1, MDM(Euclidean); pipeline, args...) # [0.721]

## b) using a Ridge logistic regression model in the tangent space (TS)
crval(EXAMPLE_P300_1, ENLR(; alpha = 0); args...) # [non-deterministic]

## b) using a LASSO logistic regression model in the TS
crval(EXAMPLE_P300_1, ENLR(); args...) # [non-deterministic]

## b) with Recentering and projecting the data onto the TS at the
## identity matrix (this avoids the computation of the barycenter)
crval(EXAMPLE_P300_1, ENLR(); meanISR=I, pipeline, args...) 
# [non-deterministic]

# ====================================

# c) Motor Imagery data: standard pipeline (MDM classifier) with 
# artifact rejection, using classes "feet" and "right_hand"
args = (bandPass = (8, 32), upperLimit = 1, classes=["feet", "right_hand"])
crval(EXAMPLE_MI_1; args...) # [0.74]

## c) with a very fast pre-conditioning
pipeline = @→ Recenter → Equalize
crval(EXAMPLE_MI_1, MDM(Euclidean); pipeline, args...) # [0.729]

...

```
"""    
function crval( filename    :: AbstractString, 
                model       :: MLmodel = MDM(Fisher);
        # Arguments passed to both encode and crval
        verbose     :: Bool = true,
        threaded    :: Bool = true,
	    # Arguments passed to readNY
        toFloat64   :: Bool = true,
        bandStop    :: Tuple = (),
        bandPass    :: Tuple = (),
        bsDesign    :: DSP.ZeroPoleGain = Butterworth(8),
        bpDesign    :: DSP.ZeroPoleGain = Butterworth(4),
        rate        :: Union{Real, Rational, Int} = 1,
        upperLimit  :: Union{Real, Int} = 0,
        classes   :: Union{Bool, Vector{String}} = true, 
        stdClass    :: Bool = true,
	    # Arguments passed to encode
        covtype = LShrLW,
        targetLabel :: String = "target",
        overlapping :: Bool = false,
        weights = :a,
        pcadim      :: Int = 8,
        standardize :: Bool = false,
        lags        :: Union{Int, AbstractVector{<:Integer}} = 0,
        tikh        :: Union{Real, Int} = 0,
        useBLAS     :: Bool = true,
        reg         :: Symbol = :rmt,
        tol         :: Real = 1e-6,
        maxiter     :: Int = 200,
	    # Arguments passed to crval
        pipeline    :: Union{Pipeline, Nothing} = nothing,
        nFolds      :: Int = 8,
        seed        :: Int = 0,
        scoring     :: Symbol = :b,
        hypTest     :: Union{Symbol, Nothing} = :Bayle,
        outModels   :: Bool = false,
        fitArgs...)

    # Read session data: Eegle.InOut.readNY
    o = readNY( filename; 
                toFloat64, 
                bandStop, bandPass, bsDesign, bpDesign,
                rate,
                upperLimit,
                classes,
                stdClass)

    # Encode trials: 
    𝐂 = encode( o;
                # paradigm = o.paradigm,
                covtype,
                targetLabel,
                overlapping,
                weights,
                pcadim,
                standardize,
                lags,
                tikh,
                useBLAS,
                reg,
                tol,
                maxiter,
                verbose,
                threaded)

    # Cross-validation: PosDefManifoldML.crval                
    return crval(model, 𝐂, o.y; 
                pipeline,
                nFolds,
                scoring,
                seed,
                hypTest,
                outModels,
                verbose,
                ⏩ = threaded,
                fitArgs...)
    
end

end # module
