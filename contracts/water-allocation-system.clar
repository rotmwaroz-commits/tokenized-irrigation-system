;; Tokenized Smart Irrigation Management System
;; A decentralized platform for farmers to share and pay for water usage per time slot

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-registered (err u101))
(define-constant err-already-registered (err u102))
(define-constant err-insufficient-deposit (err u103))
(define-constant err-slot-unavailable (err u104))
(define-constant err-invalid-slot (err u105))
(define-constant err-slot-not-found (err u106))
(define-constant err-not-slot-owner (err u107))
(define-constant err-slot-already-completed (err u108))
(define-constant err-slot-not-active (err u109))
(define-constant err-invalid-time (err u110))
(define-constant err-invalid-flow-rate (err u111))
(define-constant err-zone-capacity-exceeded (err u112))
(define-constant err-withdrawal-failed (err u113))
(define-constant err-invalid-duration (err u114))
(define-constant err-insufficient-balance (err u115))

;; Data Variables
(define-data-var slot-counter uint u0)
(define-data-var base-price-per-hour uint u1000)
(define-data-var flow-rate-multiplier uint u10)
(define-data-var max-zone-capacity uint u5)
(define-data-var emergency-mode bool false)

;; Data Maps

;; Farmer registration and balance tracking
(define-map farmers
  principal
  {
    registered: bool,
    deposit-balance: uint,
    total-usage: uint,
    total-paid: uint,
    registration-time: uint,
    active-slots: uint
  }
)

;; Water allocation slots
(define-map irrigation-slots
  uint
  {
    farmer: principal,
    start-time: uint,
    duration: uint,
    flow-rate: uint,
    zone-id: uint,
    status: (string-ascii 20),
    estimated-cost: uint,
    actual-cost: uint,
    booking-time: uint,
    completion-time: uint
  }
)

;; Zone capacity tracking
(define-map zone-usage
  { zone-id: uint, time-slot: uint }
  { active-bookings: uint }
)

;; Farmer usage history
(define-map usage-history
  { farmer: principal, slot-id: uint }
  {
    water-used: uint,
    duration-used: uint,
    cost: uint,
    timestamp: uint
  }
)

;; Zone configuration
(define-map zone-config
  uint
  {
    name: (string-ascii 50),
    max-flow-rate: uint,
    price-modifier: uint,
    maintenance-mode: bool
  }
)

;; Read-only functions

(define-read-only (get-farmer-info (farmer principal))
  (map-get? farmers farmer)
)

(define-read-only (get-slot-info (slot-id uint))
  (map-get? irrigation-slots slot-id)
)

(define-read-only (get-zone-usage (zone-id uint) (time-slot uint))
  (default-to { active-bookings: u0 }
    (map-get? zone-usage { zone-id: zone-id, time-slot: time-slot })
  )
)

(define-read-only (get-usage-history (farmer principal) (slot-id uint))
  (map-get? usage-history { farmer: farmer, slot-id: slot-id })
)

(define-read-only (get-zone-config (zone-id uint))
  (map-get? zone-config zone-id)
)

(define-read-only (get-base-price)
  (var-get base-price-per-hour)
)

(define-read-only (get-flow-rate-multiplier)
  (var-get flow-rate-multiplier)
)

(define-read-only (get-slot-counter)
  (var-get slot-counter)
)

(define-read-only (is-emergency-mode)
  (var-get emergency-mode)
)

(define-read-only (calculate-estimated-cost (duration uint) (flow-rate uint) (zone-id uint))
  (let
    (
      (hours (/ duration u3600))
      (base-cost (* hours (var-get base-price-per-hour)))
      (flow-cost (* flow-rate (var-get flow-rate-multiplier)))
      (zone-modifier (default-to u100 (get price-modifier (map-get? zone-config zone-id))))
    )
    (/ (* (+ base-cost flow-cost) zone-modifier) u100)
  )
)

(define-read-only (check-slot-availability (zone-id uint) (start-time uint))
  (let
    (
      (time-slot (/ start-time u3600))
      (current-usage (get active-bookings (get-zone-usage zone-id time-slot)))
    )
    (< current-usage (var-get max-zone-capacity))
  )
)

;; Private functions

(define-private (increment-slot-counter)
  (let
    (
      (current (var-get slot-counter))
      (next (+ current u1))
    )
    (var-set slot-counter next)
    next
  )
)

(define-private (update-zone-usage (zone-id uint) (time-slot uint) (increment bool))
  (let
    (
      (current (get-zone-usage zone-id time-slot))
      (current-bookings (get active-bookings current))
      (new-bookings (if increment (+ current-bookings u1) (- current-bookings u1)))
    )
    (map-set zone-usage
      { zone-id: zone-id, time-slot: time-slot }
      { active-bookings: new-bookings }
    )
  )
)

;; Public functions

;; Register a new farmer with an initial deposit
(define-public (register-farmer (initial-deposit uint))
  (let
    (
      (caller tx-sender)
      (existing (map-get? farmers caller))
    )
    (asserts! (is-none existing) err-already-registered)
    (asserts! (>= initial-deposit u100000) err-insufficient-deposit)
    (map-set farmers caller
      {
        registered: true,
        deposit-balance: initial-deposit,
        total-usage: u0,
        total-paid: u0,
        registration-time: stacks-block-height,
        active-slots: u0
      }
    )
    (ok true)
  )
)

;; Add more deposit to farmer's balance
(define-public (add-deposit (amount uint))
  (let
    (
      (caller tx-sender)
      (farmer-data (unwrap! (map-get? farmers caller) err-not-registered))
      (new-balance (+ (get deposit-balance farmer-data) amount))
    )
    (map-set farmers caller
      (merge farmer-data { deposit-balance: new-balance })
    )
    (ok new-balance)
  )
)

;; Book an irrigation slot
(define-public (book-slot (start-time uint) (duration uint) (flow-rate uint) (zone-id uint))
  (let
    (
      (caller tx-sender)
      (farmer-data (unwrap! (map-get? farmers caller) err-not-registered))
      (slot-id (increment-slot-counter))
      (time-slot (/ start-time u3600))
      (estimated-cost (calculate-estimated-cost duration flow-rate zone-id))
      (current-balance (get deposit-balance farmer-data))
    )
    ;; Validations
    (asserts! (not (var-get emergency-mode)) err-slot-unavailable)
    (asserts! (> duration u0) err-invalid-duration)
    (asserts! (<= duration u86400) err-invalid-duration)
    (asserts! (> flow-rate u0) err-invalid-flow-rate)
    (asserts! (<= flow-rate u1000) err-invalid-flow-rate)
    (asserts! (>= start-time stacks-block-height) err-invalid-time)
    (asserts! (check-slot-availability zone-id start-time) err-zone-capacity-exceeded)
    (asserts! (>= current-balance estimated-cost) err-insufficient-balance)
    
    ;; Update zone usage
    (update-zone-usage zone-id time-slot true)
    
    ;; Deduct estimated cost from balance
    (map-set farmers caller
      (merge farmer-data 
        { 
          deposit-balance: (- current-balance estimated-cost),
          active-slots: (+ (get active-slots farmer-data) u1)
        }
      )
    )
    
    ;; Create slot
    (map-set irrigation-slots slot-id
      {
        farmer: caller,
        start-time: start-time,
        duration: duration,
        flow-rate: flow-rate,
        zone-id: zone-id,
        status: "booked",
        estimated-cost: estimated-cost,
        actual-cost: u0,
        booking-time: stacks-block-height,
        completion-time: u0
      }
    )
    
    (ok slot-id)
  )
)

;; Start using a booked slot
(define-public (start-usage (slot-id uint))
  (let
    (
      (caller tx-sender)
      (slot-data (unwrap! (map-get? irrigation-slots slot-id) err-slot-not-found))
    )
    (asserts! (is-eq caller (get farmer slot-data)) err-not-slot-owner)
    (asserts! (is-eq (get status slot-data) "booked") err-invalid-slot)
    (asserts! (>= stacks-block-height (get start-time slot-data)) err-invalid-time)
    
    (map-set irrigation-slots slot-id
      (merge slot-data { status: "active" })
    )
    
    (ok true)
  )
)

;; Complete usage and finalize payment
(define-public (complete-usage (slot-id uint))
  (let
    (
      (caller tx-sender)
      (slot-data (unwrap! (map-get? irrigation-slots slot-id) err-slot-not-found))
      (farmer-data (unwrap! (map-get? farmers caller) err-not-registered))
      (actual-duration (- stacks-block-height (get start-time slot-data)))
      (actual-cost (if (<= actual-duration (get duration slot-data))
                      (calculate-estimated-cost actual-duration (get flow-rate slot-data) (get zone-id slot-data))
                      (get estimated-cost slot-data)))
      (refund-amount (if (< actual-cost (get estimated-cost slot-data))
                        (- (get estimated-cost slot-data) actual-cost)
                        u0))
      (time-slot (/ (get start-time slot-data) u3600))
    )
    (asserts! (is-eq caller (get farmer slot-data)) err-not-slot-owner)
    (asserts! (is-eq (get status slot-data) "active") err-slot-not-active)
    
    ;; Update zone usage
    (update-zone-usage (get zone-id slot-data) time-slot false)
    
    ;; Process refund if applicable
    (if (> refund-amount u0)
      (map-set farmers caller
        (merge farmer-data 
          { 
            deposit-balance: (+ (get deposit-balance farmer-data) refund-amount),
            total-usage: (+ (get total-usage farmer-data) actual-duration),
            total-paid: (+ (get total-paid farmer-data) actual-cost),
            active-slots: (- (get active-slots farmer-data) u1)
          }
        )
      )
      (map-set farmers caller
        (merge farmer-data 
          { 
            total-usage: (+ (get total-usage farmer-data) actual-duration),
            total-paid: (+ (get total-paid farmer-data) actual-cost),
            active-slots: (- (get active-slots farmer-data) u1)
          }
        )
      )
    )
    
    ;; Update slot status
    (map-set irrigation-slots slot-id
      (merge slot-data 
        { 
          status: "completed",
          actual-cost: actual-cost,
          completion-time: stacks-block-height
        }
      )
    )
    
    ;; Record usage history
    (map-set usage-history
      { farmer: caller, slot-id: slot-id }
      {
        water-used: (* (get flow-rate slot-data) actual-duration),
        duration-used: actual-duration,
        cost: actual-cost,
        timestamp: stacks-block-height
      }
    )
    
    (ok { actual-cost: actual-cost, refund: refund-amount })
  )
)

;; Cancel a booked slot before it starts
(define-public (cancel-slot (slot-id uint))
  (let
    (
      (caller tx-sender)
      (slot-data (unwrap! (map-get? irrigation-slots slot-id) err-slot-not-found))
      (farmer-data (unwrap! (map-get? farmers caller) err-not-registered))
      (time-slot (/ (get start-time slot-data) u3600))
    )
    (asserts! (is-eq caller (get farmer slot-data)) err-not-slot-owner)
    (asserts! (is-eq (get status slot-data) "booked") err-invalid-slot)
    (asserts! (< stacks-block-height (get start-time slot-data)) err-invalid-time)
    
    ;; Update zone usage
    (update-zone-usage (get zone-id slot-data) time-slot false)
    
    ;; Refund estimated cost
    (map-set farmers caller
      (merge farmer-data 
        { 
          deposit-balance: (+ (get deposit-balance farmer-data) (get estimated-cost slot-data)),
          active-slots: (- (get active-slots farmer-data) u1)
        }
      )
    )
    
    ;; Update slot status
    (map-set irrigation-slots slot-id
      (merge slot-data { status: "cancelled" })
    )
    
    (ok (get estimated-cost slot-data))
  )
)

;; Withdraw available balance
(define-public (withdraw-balance (amount uint))
  (let
    (
      (caller tx-sender)
      (farmer-data (unwrap! (map-get? farmers caller) err-not-registered))
      (available-balance (get deposit-balance farmer-data))
    )
    (asserts! (>= available-balance amount) err-insufficient-balance)
    (asserts! (> amount u0) err-withdrawal-failed)
    
    (map-set farmers caller
      (merge farmer-data { deposit-balance: (- available-balance amount) })
    )
    
    (ok amount)
  )
)

;; Admin functions

(define-public (set-base-price (new-price uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set base-price-per-hour new-price)
    (ok true)
  )
)

(define-public (set-flow-rate-multiplier (new-multiplier uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set flow-rate-multiplier new-multiplier)
    (ok true)
  )
)

(define-public (set-max-zone-capacity (new-capacity uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set max-zone-capacity new-capacity)
    (ok true)
  )
)

(define-public (toggle-emergency-mode)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set emergency-mode (not (var-get emergency-mode)))
    (ok (var-get emergency-mode))
  )
)

(define-public (configure-zone (zone-id uint) (name (string-ascii 50)) (max-flow uint) (price-mod uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set zone-config zone-id
      {
        name: name,
        max-flow-rate: max-flow,
        price-modifier: price-mod,
        maintenance-mode: false
      }
    )
    (ok true)
  )
)

(define-public (toggle-zone-maintenance (zone-id uint))
  (let
    (
      (zone-data (unwrap! (map-get? zone-config zone-id) err-invalid-slot))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set zone-config zone-id
      (merge zone-data { maintenance-mode: (not (get maintenance-mode zone-data)) })
    )
    (ok true)
  )
)

;; title: water-allocation-system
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

