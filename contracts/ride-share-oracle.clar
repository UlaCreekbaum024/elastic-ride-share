;; ride-share-oracle.clar
;; Feeds and aggregates off-chain data for ride-share
;; Smart contract suite focusing on user privacy, verifiability, and low-friction UX

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-unauthorized (err u101))
(define-constant err-invalid-params (err u102))
(define-constant err-not-found (err u103))
(define-constant err-already-completed (err u104))
(define-constant err-already-cancelled (err u105))
(define-constant err-insufficient-balance (err u106))
(define-constant err-invalid-status (err u107))
(define-constant err-driver-unavailable (err u108))

;; Ride statuses
(define-constant status-requested u1)
(define-constant status-accepted u2)
(define-constant status-in-progress u3)
(define-constant status-completed u4)
(define-constant status-cancelled u5)
(define-constant status-disputed u6)

;; Base fare and per-km rate
(define-constant base-fare u10000)
(define-constant per-km-rate u1000)

;; Platform fee (5% = 500 bps)
(define-constant platform-fee-bps u500)

;; Data Variables
(define-data-var contract-admin principal contract-owner)
(define-data-var next-ride-id uint u1)
(define-data-var next-driver-id uint u1)
(define-data-var total-rides uint u0)
(define-data-var total-completed-rides uint u0)
(define-data-var total-fees-collected uint u0)
(define-data-var contract-paused bool false)

;; Data Maps

;; Ride information
(define-map rides
  uint
  {
    rider: principal,
    driver: (optional principal),
    estimated-fare: uint,
    actual-fare: uint,
    distance-km: uint,
    status: uint,
    created-at: uint,
    started-at: (optional uint),
    completed-at: (optional uint),
    escrowed-amount: uint
  }
)

;; Driver registry
(define-map drivers
  principal
  {
    id: uint,
    active: bool,
    total-rides: uint,
    rating: uint,
    total-earnings: uint,
    registered-at: uint
  }
)

;; Rider information
(define-map riders
  principal
  {
    total-rides: uint,
    rating: uint,
    total-spent: uint
  }
)

;; Oracle price data
(define-map price-data
  (string-ascii 20)
  {
    price: uint,
    updated-at: uint
  }
)

;; Ride ratings
(define-map ride-ratings
  uint
  {
    rider-rating: (optional uint),
    driver-rating: (optional uint),
    rated-at: uint
  }
)

;; Dispute records
(define-map disputes
  uint
  {
    initiator: principal,
    reason: (string-ascii 200),
    created-at: uint,
    resolved: bool,
    resolution: (optional (string-ascii 200))
  }
)

;; Read-only functions

(define-read-only (get-admin)
  (var-get contract-admin)
)

(define-read-only (is-paused)
  (var-get contract-paused)
)

(define-read-only (get-ride-details (ride-id uint))
  (map-get? rides ride-id)
)

(define-read-only (get-driver-info (driver principal))
  (map-get? drivers driver)
)

(define-read-only (get-rider-info (rider principal))
  (map-get? riders rider)
)

(define-read-only (get-price-data (key (string-ascii 20)))
  (map-get? price-data key)
)

(define-read-only (get-ride-rating (ride-id uint))
  (map-get? ride-ratings ride-id)
)

(define-read-only (get-dispute (ride-id uint))
  (map-get? disputes ride-id)
)

(define-read-only (calculate-fare (distance-km uint))
  (+ base-fare (* distance-km per-km-rate))
)

(define-read-only (calculate-platform-fee (fare uint))
  (/ (* fare platform-fee-bps) u10000)
)

(define-read-only (is-driver-available (driver principal))
  (match (map-get? drivers driver)
    driver-data (get active driver-data)
    false
  )
)

;; Private functions

(define-private (validate-ride-params (distance-km uint) (estimated-fare uint))
  (and (> distance-km u0) (>= estimated-fare base-fare))
)

;; Public functions

(define-public (register-as-driver)
  (let
    (
      (driver-id (var-get next-driver-id))
    )
    (asserts! (is-none (map-get? drivers tx-sender)) err-invalid-params)
    
    (map-set drivers tx-sender
      {
        id: driver-id,
        active: true,
        total-rides: u0,
        rating: u50,
        total-earnings: u0,
        registered-at: stacks-block-height
      }
    )
    
    (var-set next-driver-id (+ driver-id u1))
    (ok driver-id)
  )
)

(define-public (request-ride (distance-km uint) (estimated-fare uint))
  (begin
    (asserts! (not (var-get contract-paused)) err-unauthorized)
    (asserts! (validate-ride-params distance-km estimated-fare) err-invalid-params)
    
    (let
      (
        (ride-id (var-get next-ride-id))
        (calculated-fare (calculate-fare distance-km))
      )
      ;; Transfer escrow to contract
      (try! (stx-transfer? calculated-fare tx-sender (as-contract tx-sender)))
      
      ;; Create ride
      (map-set rides ride-id
        {
          rider: tx-sender,
          driver: none,
          estimated-fare: estimated-fare,
          actual-fare: u0,
          distance-km: distance-km,
          status: status-requested,
          created-at: stacks-block-height,
          started-at: none,
          completed-at: none,
          escrowed-amount: calculated-fare
        }
      )
      
      ;; Initialize rider info if needed
      (match (map-get? riders tx-sender)
        rider-data
          (map-set riders tx-sender
            (merge rider-data { total-rides: (+ (get total-rides rider-data) u1) })
          )
        (map-set riders tx-sender
          { total-rides: u1, rating: u50, total-spent: u0 }
        )
      )
      
      (var-set next-ride-id (+ ride-id u1))
      (var-set total-rides (+ (var-get total-rides) u1))
      (ok ride-id)
    )
  )
)

(define-public (accept-ride (ride-id uint))
  (match (map-get? rides ride-id)
    ride-data
      (begin
        (asserts! (is-driver-available tx-sender) err-driver-unavailable)
        (asserts! (is-eq (get status ride-data) status-requested) err-invalid-status)
        
        (map-set rides ride-id
          (merge ride-data
            {
              driver: (some tx-sender),
              status: status-accepted
            }
          )
        )
        (ok true)
      )
    err-not-found
  )
)

(define-public (start-ride (ride-id uint))
  (match (map-get? rides ride-id)
    ride-data
      (begin
        (asserts! (is-eq (some tx-sender) (get driver ride-data)) err-unauthorized)
        (asserts! (is-eq (get status ride-data) status-accepted) err-invalid-status)
        
        (map-set rides ride-id
          (merge ride-data
            {
              status: status-in-progress,
              started-at: (some stacks-block-height)
            }
          )
        )
        (ok true)
      )
    err-not-found
  )
)

(define-public (complete-ride (ride-id uint) (actual-distance uint))
  (match (map-get? rides ride-id)
    ride-data
      (begin
        (asserts! (is-eq (some tx-sender) (get driver ride-data)) err-unauthorized)
        (asserts! (is-eq (get status ride-data) status-in-progress) err-invalid-status)
        
        (let
          (
            (actual-fare (calculate-fare actual-distance))
            (platform-fee (calculate-platform-fee actual-fare))
            (driver-payment (- actual-fare platform-fee))
            (refund (if (> (get escrowed-amount ride-data) actual-fare)
                       (- (get escrowed-amount ride-data) actual-fare)
                       u0))
          )
          ;; Pay driver
          (try! (as-contract (stx-transfer? driver-payment tx-sender tx-sender)))
          
          ;; Refund rider if applicable
          (if (> refund u0)
            (try! (as-contract (stx-transfer? refund tx-sender (get rider ride-data))))
            true
          )
          
          ;; Update ride
          (map-set rides ride-id
            (merge ride-data
              {
                actual-fare: actual-fare,
                status: status-completed,
                completed-at: (some stacks-block-height)
              }
            )
          )
          
          ;; Update driver stats
          (match (map-get? drivers tx-sender)
            driver-info
              (map-set drivers tx-sender
                (merge driver-info
                  {
                    total-rides: (+ (get total-rides driver-info) u1),
                    total-earnings: (+ (get total-earnings driver-info) driver-payment)
                  }
                )
              )
            false
          )
          
          ;; Update rider stats
          (match (map-get? riders (get rider ride-data))
            rider-info
              (map-set riders (get rider ride-data)
                (merge rider-info
                  { total-spent: (+ (get total-spent rider-info) actual-fare) }
                )
              )
            false
          )
          
          (var-set total-completed-rides (+ (var-get total-completed-rides) u1))
          (var-set total-fees-collected (+ (var-get total-fees-collected) platform-fee))
          (ok actual-fare)
        )
      )
    err-not-found
  )
)

(define-public (cancel-ride (ride-id uint))
  (match (map-get? rides ride-id)
    ride-data
      (begin
        (asserts! (or (is-eq tx-sender (get rider ride-data))
                     (is-eq (some tx-sender) (get driver ride-data))) err-unauthorized)
        (asserts! (< (get status ride-data) status-in-progress) err-invalid-status)
        
        ;; Refund escrowed amount to rider
        (try! (as-contract (stx-transfer? (get escrowed-amount ride-data) 
                                         tx-sender 
                                         (get rider ride-data))))
        
        (map-set rides ride-id
          (merge ride-data { status: status-cancelled })
        )
        (ok true)
      )
    err-not-found
  )
)

(define-public (rate-ride (ride-id uint) (rating uint) (is-driver bool))
  (match (map-get? rides ride-id)
    ride-data
      (begin
        (asserts! (<= rating u100) err-invalid-params)
        (asserts! (is-eq (get status ride-data) status-completed) err-invalid-status)
        
        (if is-driver
          (begin
            (asserts! (is-eq (some tx-sender) (get driver ride-data)) err-unauthorized)
            (map-set ride-ratings ride-id
              (merge (default-to { rider-rating: none, driver-rating: none, rated-at: stacks-block-height }
                                 (map-get? ride-ratings ride-id))
                { rider-rating: (some rating) }
              )
            )
          )
          (begin
            (asserts! (is-eq tx-sender (get rider ride-data)) err-unauthorized)
            (map-set ride-ratings ride-id
              (merge (default-to { rider-rating: none, driver-rating: none, rated-at: stacks-block-height }
                                 (map-get? ride-ratings ride-id))
                { driver-rating: (some rating) }
              )
            )
          )
        )
        (ok true)
      )
    err-not-found
  )
)

(define-public (update-price-data (key (string-ascii 20)) (price uint))
  (begin
    (asserts! (is-eq tx-sender (var-get contract-admin)) err-owner-only)
    (map-set price-data key { price: price, updated-at: stacks-block-height })
    (ok true)
  )
)

(define-public (toggle-driver-status)
  (match (map-get? drivers tx-sender)
    driver-data
      (begin
        (map-set drivers tx-sender
          (merge driver-data { active: (not (get active driver-data)) })
        )
        (ok true)
      )
    err-not-found
  )
)

(define-public (pause-contract)
  (begin
    (asserts! (is-eq tx-sender (var-get contract-admin)) err-owner-only)
    (var-set contract-paused true)
    (ok true)
  )
)

(define-public (unpause-contract)
  (begin
    (asserts! (is-eq tx-sender (var-get contract-admin)) err-owner-only)
    (var-set contract-paused false)
    (ok true)
  )
)

(define-public (transfer-admin (new-admin principal))
  (begin
    (asserts! (is-eq tx-sender (var-get contract-admin)) err-owner-only)
    (var-set contract-admin new-admin)
    (ok true)
  )
)

;; title: ride-share-oracle
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

