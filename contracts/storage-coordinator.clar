;; Storage Coordinator Contract
;; Match storage providers with data storage needs, handle automatic payments,
;; ensure data redundancy, and manage storage node reputation and uptime

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-PROVIDER-NOT-FOUND (err u101))
(define-constant ERR-REQUEST-NOT-FOUND (err u102))
(define-constant ERR-INSUFFICIENT-CAPACITY (err u103))
(define-constant ERR-INSUFFICIENT-PAYMENT (err u104))
(define-constant ERR-INVALID-PROOF (err u105))
(define-constant ERR-ALREADY-MATCHED (err u106))
(define-constant ERR-EXPIRED-REQUEST (err u107))
(define-constant ERR-LOW-REPUTATION (err u108))
(define-constant ERR-INVALID-PARAMETERS (err u109))
(define-constant ERR-PAYMENT-FAILED (err u110))

;; Storage status constants
(define-constant STATUS-PENDING u0)
(define-constant STATUS-MATCHED u1)
(define-constant STATUS-STORING u2)
(define-constant STATUS-COMPLETED u3)
(define-constant STATUS-FAILED u4)
(define-constant STATUS-EXPIRED u5)

;; Minimum reputation score for participation
(define-constant MIN-REPUTATION u50)
(define-constant MAX-REPUTATION u100)

;; Payment and staking constants
(define-constant MIN-STAKE-AMOUNT u1000000) ;; 1 STX minimum stake
(define-constant PENALTY-PERCENTAGE u10) ;; 10% penalty for failures

;; Data Variables
(define-data-var provider-counter uint u0)
(define-data-var request-counter uint u0)
(define-data-var total-storage-capacity uint u0)
(define-data-var total-storage-used uint u0)
(define-data-var total-payments-processed uint u0)

;; Data Maps
(define-map storage-providers
  principal
  {
    name: (string-utf8 50),
    capacity-bytes: uint,
    used-bytes: uint,
    price-per-gb-per-month: uint,
    region: (string-utf8 20),
    endpoint: (string-utf8 100),
    reputation-score: uint,
    total-earnings: uint,
    uptime-percentage: uint,
    stake-amount: uint,
    registered-at: uint,
    last-heartbeat: uint,
    is-active: bool
  }
)

(define-map storage-requests
  uint
  {
    client: principal,
    size-bytes: uint,
    duration-months: uint,
    redundancy-level: uint,
    preferred-region: (string-utf8 20),
    max-price-per-gb: uint,
    total-payment: uint,
    status: uint,
    created-at: uint,
    expires-at: uint,
    matched-providers: (list 3 principal)
  }
)

(define-map storage-matches
  { request-id: uint, provider: principal }
  {
    allocated-bytes: uint,
    monthly-payment: uint,
    proof-hash: (optional (string-ascii 64)),
    last-proof-submitted: uint,
    performance-score: uint,
    is-verified: bool
  }
)

(define-map provider-reputation
  principal
  {
    total-contracts: uint,
    successful-contracts: uint,
    failed-contracts: uint,
    total-uptime-hours: uint,
    reputation-events: uint,
    last-updated: uint
  }
)

(define-map escrow-balances
  uint
  uint
)

(define-map payment-schedule
  { request-id: uint, month: uint }
  {
    amount: uint,
    paid: bool,
    due-date: uint
  }
)

;; Private Functions
(define-private (is-registered-provider (provider principal))
  (match (map-get? storage-providers provider)
    provider-info (get is-active provider-info)
    false
  )
)

(define-private (calculate-monthly-cost (size-gb uint) (price-per-gb uint))
  (* size-gb price-per-gb)
)

(define-private (bytes-to-gb (bytes uint))
  (/ bytes u1000000000)
)

(define-private (has-sufficient-capacity (provider principal) (required-bytes uint))
  (match (map-get? storage-providers provider)
    provider-info 
      (>= (- (get capacity-bytes provider-info) (get used-bytes provider-info)) required-bytes)
    false
  )
)

(define-private (update-provider-reputation (provider principal) (success bool))
  (let (
    (current-rep (default-to
      { total-contracts: u0, successful-contracts: u0, failed-contracts: u0, 
        total-uptime-hours: u0, reputation-events: u0, last-updated: u0 }
      (map-get? provider-reputation provider)
    ))
  )
    (map-set provider-reputation
      provider
      {
        total-contracts: (+ (get total-contracts current-rep) u1),
        successful-contracts: (if success 
          (+ (get successful-contracts current-rep) u1)
          (get successful-contracts current-rep)
        ),
        failed-contracts: (if success
          (get failed-contracts current-rep)
          (+ (get failed-contracts current-rep) u1)
        ),
        total-uptime-hours: (get total-uptime-hours current-rep),
        reputation-events: (+ (get reputation-events current-rep) u1),
        last-updated: block-height
      }
    )
    
    ;; Update provider's reputation score
    (let (
      (success-rate (if (> (get total-contracts current-rep) u0)
        (/ (* (get successful-contracts current-rep) u100) (get total-contracts current-rep))
        u50))
      (provider-info (unwrap-panic (map-get? storage-providers provider)))
    )
      (map-set storage-providers
        provider
        (merge provider-info
          { reputation-score: success-rate }
        )
      )
    )
  )
)

(define-private (distribute-payment (provider principal) (amount uint))
  (let (
    (provider-info (unwrap-panic (map-get? storage-providers provider)))
  )
    (unwrap-panic (stx-transfer? amount tx-sender provider))
    (map-set storage-providers
      provider
      (merge provider-info
        { total-earnings: (+ (get total-earnings provider-info) amount) }
      )
    )
    amount
  )
)

;; Public Functions
(define-public (register-storage-provider
    (name (string-utf8 50))
    (capacity-bytes uint)
    (price-per-gb-per-month uint)
    (region (string-utf8 20))
    (endpoint (string-utf8 100))
    (stake-amount uint)
  )
  (begin
    (asserts! (>= stake-amount MIN-STAKE-AMOUNT) ERR-INSUFFICIENT-PAYMENT)
    
    ;; Transfer stake to contract
    (try! (stx-transfer? stake-amount tx-sender (as-contract tx-sender)))
    
    ;; Register provider
    (map-set storage-providers
      tx-sender
      {
        name: name,
        capacity-bytes: capacity-bytes,
        used-bytes: u0,
        price-per-gb-per-month: price-per-gb-per-month,
        region: region,
        endpoint: endpoint,
        reputation-score: u75, ;; Starting reputation
        total-earnings: u0,
        uptime-percentage: u100,
        stake-amount: stake-amount,
        registered-at: block-height,
        last-heartbeat: block-height,
        is-active: true
      }
    )
    
    ;; Initialize reputation
    (map-set provider-reputation
      tx-sender
      {
        total-contracts: u0,
        successful-contracts: u0,
        failed-contracts: u0,
        total-uptime-hours: u0,
        reputation-events: u0,
        last-updated: block-height
      }
    )
    
    ;; Update global stats
    (var-set provider-counter (+ (var-get provider-counter) u1))
    (var-set total-storage-capacity (+ (var-get total-storage-capacity) capacity-bytes))
    
    (ok tx-sender)
  )
)

(define-public (request-storage
    (size-bytes uint)
    (duration-months uint)
    (redundancy-level uint)
    (preferred-region (string-utf8 20))
    (max-price-per-gb uint)
  )
  (let (
    (request-id (+ (var-get request-counter) u1))
    (size-gb (bytes-to-gb size-bytes))
    (monthly-cost (calculate-monthly-cost size-gb max-price-per-gb))
    (total-payment (* monthly-cost duration-months redundancy-level))
  )
    (asserts! (> size-bytes u0) ERR-INVALID-PARAMETERS)
    (asserts! (> duration-months u0) ERR-INVALID-PARAMETERS)
    (asserts! (and (>= redundancy-level u1) (<= redundancy-level u3)) ERR-INVALID-PARAMETERS)
    
    ;; Transfer payment to escrow
    (try! (stx-transfer? total-payment tx-sender (as-contract tx-sender)))
    
    ;; Create storage request
    (map-set storage-requests
      request-id
      {
        client: tx-sender,
        size-bytes: size-bytes,
        duration-months: duration-months,
        redundancy-level: redundancy-level,
        preferred-region: preferred-region,
        max-price-per-gb: max-price-per-gb,
        total-payment: total-payment,
        status: STATUS-PENDING,
        created-at: block-height,
        expires-at: (+ block-height u144), ;; Expires in 1 day
        matched-providers: (list)
      }
    )
    
    ;; Set escrow balance
    (map-set escrow-balances request-id total-payment)
    
    ;; Update counters
    (var-set request-counter request-id)
    
    (ok request-id)
  )
)

(define-public (match-storage-request (request-id uint))
  (let (
    (request-info (unwrap! (map-get? storage-requests request-id) ERR-REQUEST-NOT-FOUND))
  )
    (asserts! (is-registered-provider tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status request-info) STATUS-PENDING) ERR-ALREADY-MATCHED)
    (asserts! (< block-height (get expires-at request-info)) ERR-EXPIRED-REQUEST)
    
    ;; Check provider capacity and reputation
    (let (
      (provider-info (unwrap-panic (map-get? storage-providers tx-sender)))
      (required-bytes (get size-bytes request-info))
    )
      (asserts! (>= (get reputation-score provider-info) MIN-REPUTATION) ERR-LOW-REPUTATION)
      (asserts! (has-sufficient-capacity tx-sender required-bytes) ERR-INSUFFICIENT-CAPACITY)
      (asserts! (<= (get price-per-gb-per-month provider-info) (get max-price-per-gb request-info)) ERR-INSUFFICIENT-PAYMENT)
      
      ;; Create storage match
      (map-set storage-matches
        { request-id: request-id, provider: tx-sender }
        {
          allocated-bytes: required-bytes,
          monthly-payment: (calculate-monthly-cost (bytes-to-gb required-bytes) (get price-per-gb-per-month provider-info)),
          proof-hash: none,
          last-proof-submitted: u0,
          performance-score: u100,
          is-verified: false
        }
      )
      
      ;; Update provider usage
      (map-set storage-providers
        tx-sender
        (merge provider-info
          { used-bytes: (+ (get used-bytes provider-info) required-bytes) }
        )
      )
      
      ;; Update request status and add provider
      (map-set storage-requests
        request-id
        (merge request-info
          {
            status: STATUS-MATCHED,
            matched-providers: (unwrap-panic (as-max-len? (append (get matched-providers request-info) tx-sender) u3))
          }
        )
      )
      
      ;; Update global stats
      (var-set total-storage-used (+ (var-get total-storage-used) required-bytes))
      
      (ok request-id)
    )
  )
)

(define-public (submit-storage-proof
    (request-id uint)
    (proof-hash (string-ascii 64))
  )
  (let (
    (match-key { request-id: request-id, provider: tx-sender })
    (match-info (unwrap! (map-get? storage-matches match-key) ERR-PROVIDER-NOT-FOUND))
  )
    (asserts! (> (len proof-hash) u0) ERR-INVALID-PROOF)
    
    (map-set storage-matches
      match-key
      (merge match-info
        {
          proof-hash: (some proof-hash),
          last-proof-submitted: block-height,
          is-verified: true
        }
      )
    )
    
    ;; Update request status to storing
    (let (
      (request-info (unwrap-panic (map-get? storage-requests request-id)))
    )
      (map-set storage-requests
        request-id
        (merge request-info { status: STATUS-STORING })
      )
    )
    
    (ok true)
  )
)

(define-public (heartbeat-update (uptime-hours uint))
  (let (
    (provider-info (unwrap! (map-get? storage-providers tx-sender) ERR-PROVIDER-NOT-FOUND))
  )
    (map-set storage-providers
      tx-sender
      (merge provider-info
        {
          last-heartbeat: block-height,
          uptime-percentage: (if (> uptime-hours u100) u100 uptime-hours) ;; Simplified uptime calculation
        }
      )
    )
    
    ;; Update reputation uptime tracking
    (let (
      (rep-info (unwrap-panic (map-get? provider-reputation tx-sender)))
    )
      (map-set provider-reputation
        tx-sender
        (merge rep-info
          { total-uptime-hours: (+ (get total-uptime-hours rep-info) uptime-hours) }
        )
      )
    )
    
    (ok true)
  )
)

(define-public (complete-storage-contract (request-id uint))
  (let (
    (match-key { request-id: request-id, provider: tx-sender })
    (match-info (unwrap! (map-get? storage-matches match-key) ERR-PROVIDER-NOT-FOUND))
    (request-info (unwrap! (map-get? storage-requests request-id) ERR-REQUEST-NOT-FOUND))
  )
    (asserts! (get is-verified match-info) ERR-INVALID-PROOF)
    
    ;; Mark as completed and update reputation
    (update-provider-reputation tx-sender true)
    
    ;; Process final payment
    (let (
      (final-payment (get monthly-payment match-info))
    )
      (try! (as-contract (stx-transfer? final-payment tx-sender tx-sender)))
      
      ;; Update provider earnings
      (let (
        (provider-info (unwrap-panic (map-get? storage-providers tx-sender)))
      )
        (map-set storage-providers
          tx-sender
          (merge provider-info
            { total-earnings: (+ (get total-earnings provider-info) final-payment) }
          )
        )
      )
    )
    
    (ok true)
  )
)

;; Read-only functions
(define-read-only (get-provider-details (provider principal))
  (map-get? storage-providers provider)
)

(define-read-only (get-storage-request (request-id uint))
  (map-get? storage-requests request-id)
)

(define-read-only (get-storage-match (request-id uint) (provider principal))
  (map-get? storage-matches { request-id: request-id, provider: provider })
)

(define-read-only (get-provider-reputation (provider principal))
  (map-get? provider-reputation provider)
)

(define-read-only (get-network-stats)
  {
    total-providers: (var-get provider-counter),
    total-requests: (var-get request-counter),
    total-capacity: (var-get total-storage-capacity),
    total-used: (var-get total-storage-used),
    utilization-rate: (if (> (var-get total-storage-capacity) u0)
      (/ (* (var-get total-storage-used) u100) (var-get total-storage-capacity))
      u0
    ),
    total-payments: (var-get total-payments-processed)
  }
)

(define-read-only (calculate-storage-cost (size-bytes uint) (duration-months uint) (redundancy-level uint) (price-per-gb uint))
  (let (
    (size-gb (bytes-to-gb size-bytes))
    (monthly-cost (calculate-monthly-cost size-gb price-per-gb))
  )
    (* monthly-cost duration-months redundancy-level)
  )
)

(define-read-only (get-escrow-balance (request-id uint))
  (map-get? escrow-balances request-id)
)
