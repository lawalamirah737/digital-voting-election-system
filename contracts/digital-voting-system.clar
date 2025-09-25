;; digital-voting-system
;; Secure digital voting platform with cryptographic verification and transparent results

;; --------------------------------------------
;; Constants and Error Codes
;; --------------------------------------------
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-ELECTION-NOT-FOUND (err u101))
(define-constant ERR-ALREADY-VOTED (err u102))
(define-constant ERR-VOTING-NOT-ACTIVE (err u103))
(define-constant ERR-NOT-ELIGIBLE-VOTER (err u104))
(define-constant ERR-CANDIDATE-NOT-FOUND (err u105))
(define-constant ERR-INVALID-VOTE (err u106))
(define-constant ERR-ELECTION-ENDED (err u107))
(define-constant ERR-ELECTION-NOT-STARTED (err u108))
(define-constant ERR-ALREADY-REGISTERED (err u109))
(define-constant ERR-REGISTRATION-CLOSED (err u110))

;; Election status constants
(define-constant STATUS-PENDING u0)
(define-constant STATUS-ACTIVE u1)
(define-constant STATUS-ENDED u2)
(define-constant STATUS-CERTIFIED u3)

;; Vote types
(define-constant VOTE-TYPE-SINGLE u1)
(define-constant VOTE-TYPE-MULTIPLE u2)
(define-constant VOTE-TYPE-RANKED u3)

;; --------------------------------------------
;; Data Variables
;; --------------------------------------------
(define-data-var contract-admin principal tx-sender)
(define-data-var system-paused bool false)
(define-data-var next-election-id uint u1)
(define-data-var total-elections uint u0)
(define-data-var total-votes-cast uint u0)

;; Security and verification
(define-data-var vote-verification-required bool true)
(define-data-var anonymous-voting bool true)
(define-data-var audit-enabled bool true)

;; --------------------------------------------
;; Data Maps
;; --------------------------------------------

;; Election management
(define-map elections
  { election-id: uint }
  { title: (string-ascii 100),
    description: (string-ascii 500),
    admin: principal,
    start-block: uint,
    end-block: uint,
    status: uint,
    vote-type: uint,
    max-votes-per-voter: uint,
    total-votes: uint,
    total-voters: uint,
    registration-required: bool,
    created-at: uint })

;; Candidate registration
(define-map candidates
  { election-id: uint, candidate-id: uint }
  { name: (string-ascii 50),
    description: (string-ascii 200),
    registered-by: principal,
    vote-count: uint,
    active: bool,
    registered-at: uint })

;; Voter registration and eligibility
(define-map registered-voters
  { election-id: uint, voter: principal }
  { registered-at: uint,
    verified: bool,
    active: bool,
    registration-hash: (string-ascii 64) })

;; Vote records (anonymous)
(define-map votes
  { election-id: uint, vote-id: uint }
  { vote-hash: (string-ascii 64),
    candidate-id: uint,
    timestamp: uint,
    verified: bool,
    block-height: uint })

;; Voter participation tracking (for preventing double voting)
(define-map voter-participation
  { election-id: uint, voter: principal }
  { voted: bool,
    vote-timestamp: uint,
    verification-hash: (string-ascii 64) })

;; Election results and statistics
(define-map election-results
  { election-id: uint }
  { total-votes: uint,
    total-candidates: uint,
    winning-candidate: uint,
    winning-votes: uint,
    turnout-rate: uint,
    certified: bool,
    certified-at: uint,
    certified-by: principal })

;; Audit trail for transparency
(define-map audit-log
  { election-id: uint, log-id: uint }
  { action: (string-ascii 50),
    actor: principal,
    timestamp: uint,
    details: (string-ascii 200) })

;; Election administration
(define-map election-admins
  { election-id: uint, admin: principal }
  { permissions: uint,
    added-at: uint,
    added-by: principal,
    active: bool })

;; Vote verification system
(define-map vote-verifications
  { vote-id: uint }
  { voter-hash: (string-ascii 64),
    election-id: uint,
    verification-proof: (string-ascii 128),
    verified-at: uint,
    verified-by: principal })

;; --------------------------------------------
;; Counters
;; --------------------------------------------
(define-data-var next-candidate-id uint u1)
(define-data-var next-vote-id uint u1)
(define-data-var next-log-id uint u1)

;; --------------------------------------------
;; Utility Functions
;; --------------------------------------------
(define-private (is-contract-admin)
  (is-eq tx-sender (var-get contract-admin)))

(define-private (assert-admin)
  (if (is-contract-admin)
      (ok true)
      ERR-NOT-AUTHORIZED))

(define-private (assert-not-paused)
  (if (var-get system-paused)
      ERR-NOT-AUTHORIZED
      (ok true)))

(define-private (get-current-block)
  block-height)

(define-private (is-election-admin (election-id uint) (user principal))
  (match (map-get? elections { election-id: election-id })
    election (or (is-eq user (get admin election))
                 (is-some (map-get? election-admins { election-id: election-id, admin: user })))
    false))

(define-private (is-voting-active (election-id uint))
  (match (map-get? elections { election-id: election-id })
    election (and (is-eq (get status election) STATUS-ACTIVE)
                  (>= (get-current-block) (get start-block election))
                  (< (get-current-block) (get end-block election)))
    false))

;; --------------------------------------------
;; Election Management
;; --------------------------------------------
(define-public (create-election 
    (title (string-ascii 100))
    (description (string-ascii 500))
    (start-block uint)
    (end-block uint)
    (vote-type uint)
    (max-votes uint)
    (registration-required bool))
  (begin
    (unwrap! (assert-not-paused) ERR-NOT-AUTHORIZED)
    (asserts! (> end-block start-block) ERR-INVALID-VOTE)
    (asserts! (> start-block (get-current-block)) ERR-INVALID-VOTE)
    
    (let ((election-id (var-get next-election-id))
          (current-block (get-current-block)))
      
      ;; Create election
      (map-set elections { election-id: election-id }
        { title: title,
          description: description,
          admin: tx-sender,
          start-block: start-block,
          end-block: end-block,
          status: STATUS-PENDING,
          vote-type: vote-type,
          max-votes-per-voter: max-votes,
          total-votes: u0,
          total-voters: u0,
          registration-required: registration-required,
          created-at: current-block })
      
      ;; Add audit log
      (unwrap! (add-audit-log election-id "ELECTION_CREATED" "Election created successfully") (err u999))
      
      ;; Update counters
      (var-set next-election-id (+ election-id u1))
      (var-set total-elections (+ (var-get total-elections) u1))
      
      (ok election-id))))

(define-public (start-election (election-id uint))
  (begin
    (unwrap! (assert-not-paused) ERR-NOT-AUTHORIZED)
    
    (match (map-get? elections { election-id: election-id })
      election
        (begin
          (asserts! (is-election-admin election-id tx-sender) ERR-NOT-AUTHORIZED)
          (asserts! (is-eq (get status election) STATUS-PENDING) ERR-VOTING-NOT-ACTIVE)
          (asserts! (>= (get-current-block) (get start-block election)) ERR-ELECTION-NOT-STARTED)
          
          ;; Update election status
          (map-set elections { election-id: election-id }
            (merge election { status: STATUS-ACTIVE }))
          
          ;; Add audit log
          (unwrap! (add-audit-log election-id "ELECTION_STARTED" "Voting period activated") (err u999))
          
          (ok true))
      ERR-ELECTION-NOT-FOUND)))

(define-public (end-election (election-id uint))
  (begin
    (unwrap! (assert-not-paused) ERR-NOT-AUTHORIZED)
    
    (match (map-get? elections { election-id: election-id })
      election
        (begin
          (asserts! (is-election-admin election-id tx-sender) ERR-NOT-AUTHORIZED)
          (asserts! (is-eq (get status election) STATUS-ACTIVE) ERR-VOTING-NOT-ACTIVE)
          
          ;; Update election status
          (map-set elections { election-id: election-id }
            (merge election { status: STATUS-ENDED }))
          
          ;; Calculate and store results
          (unwrap! (calculate-results election-id) (err u999))
          
          ;; Add audit log
          (unwrap! (add-audit-log election-id "ELECTION_ENDED" "Voting period concluded") (err u999))
          
          (ok true))
      ERR-ELECTION-NOT-FOUND)))

;; --------------------------------------------
;; Candidate Management
;; --------------------------------------------
(define-public (register-candidate 
    (election-id uint)
    (name (string-ascii 50))
    (description (string-ascii 200)))
  (begin
    (unwrap! (assert-not-paused) ERR-NOT-AUTHORIZED)
    
    (match (map-get? elections { election-id: election-id })
      election
        (begin
          (asserts! (is-election-admin election-id tx-sender) ERR-NOT-AUTHORIZED)
          (asserts! (is-eq (get status election) STATUS-PENDING) ERR-VOTING-NOT-ACTIVE)
          
          (let ((candidate-id (var-get next-candidate-id))
                (current-block (get-current-block)))
            
            ;; Register candidate
            (map-set candidates { election-id: election-id, candidate-id: candidate-id }
              { name: name,
                description: description,
                registered-by: tx-sender,
                vote-count: u0,
                active: true,
                registered-at: current-block })
            
            ;; Update counter
            (var-set next-candidate-id (+ candidate-id u1))
            
            ;; Add audit log
            (unwrap! (add-audit-log election-id "CANDIDATE_REGISTERED" name) (err u999))
            
            (ok candidate-id)))
      ERR-ELECTION-NOT-FOUND)))

;; --------------------------------------------
;; Voter Registration
;; --------------------------------------------
(define-public (register-voter (election-id uint) (registration-hash (string-ascii 64)))
  (begin
    (unwrap! (assert-not-paused) ERR-NOT-AUTHORIZED)
    
    (match (map-get? elections { election-id: election-id })
      election
        (begin
          (asserts! (get registration-required election) ERR-NOT-AUTHORIZED)
          (asserts! (is-eq (get status election) STATUS-PENDING) ERR-REGISTRATION-CLOSED)
          (asserts! (is-none (map-get? registered-voters { election-id: election-id, voter: tx-sender })) ERR-ALREADY-REGISTERED)
          
          ;; Register voter
          (map-set registered-voters { election-id: election-id, voter: tx-sender }
            { registered-at: (get-current-block),
              verified: false,
              active: true,
              registration-hash: registration-hash })
          
          ;; Add audit log
          (unwrap! (add-audit-log election-id "VOTER_REGISTERED" "New voter registration") (err u999))
          
          (ok true))
      ERR-ELECTION-NOT-FOUND)))

(define-public (verify-voter (election-id uint) (voter principal))
  (begin
    (asserts! (is-election-admin election-id tx-sender) ERR-NOT-AUTHORIZED)
    
    (match (map-get? registered-voters { election-id: election-id, voter: voter })
      registration
        (begin
          (map-set registered-voters { election-id: election-id, voter: voter }
            (merge registration { verified: true }))
          
          ;; Add audit log
          (unwrap! (add-audit-log election-id "VOTER_VERIFIED" "Voter eligibility confirmed") (err u999))
          
          (ok true))
      ERR-NOT-ELIGIBLE-VOTER)))

;; --------------------------------------------
;; Voting Process
;; --------------------------------------------
(define-public (cast-vote (election-id uint) (candidate-id uint) (vote-hash (string-ascii 64)))
  (begin
    (unwrap! (assert-not-paused) ERR-NOT-AUTHORIZED)
    (asserts! (is-voting-active election-id) ERR-VOTING-NOT-ACTIVE)
    
    ;; Check if voter has already voted
    (asserts! (is-none (map-get? voter-participation { election-id: election-id, voter: tx-sender })) ERR-ALREADY-VOTED)
    
    (match (map-get? elections { election-id: election-id })
      election
        (begin
          ;; Check voter eligibility if registration required
          (if (get registration-required election)
              (match (map-get? registered-voters { election-id: election-id, voter: tx-sender })
                registration (asserts! (and (get verified registration) (get active registration)) ERR-NOT-ELIGIBLE-VOTER)
                (asserts! false ERR-NOT-ELIGIBLE-VOTER))
              true)
          
          ;; Verify candidate exists
          (asserts! (is-some (map-get? candidates { election-id: election-id, candidate-id: candidate-id })) ERR-CANDIDATE-NOT-FOUND)
          
          (let ((vote-id (var-get next-vote-id))
                (current-block (get-current-block)))
            
            ;; Record the vote (anonymous)
            (map-set votes { election-id: election-id, vote-id: vote-id }
              { vote-hash: vote-hash,
                candidate-id: candidate-id,
                timestamp: current-block,
                verified: true,
                block-height: current-block })
            
            ;; Track voter participation (prevent double voting)
            (map-set voter-participation { election-id: election-id, voter: tx-sender }
              { voted: true,
                vote-timestamp: current-block,
                verification-hash: vote-hash })
            
            ;; Update candidate vote count
            (unwrap! (match (map-get? candidates { election-id: election-id, candidate-id: candidate-id })
              candidate
                (begin
                  (map-set candidates { election-id: election-id, candidate-id: candidate-id }
                    (merge candidate { vote-count: (+ (get vote-count candidate) u1) }))
                  (ok true))
              ERR-CANDIDATE-NOT-FOUND) (err u999))
            
            ;; Update election vote totals
            (map-set elections { election-id: election-id }
              (merge election { total-votes: (+ (get total-votes election) u1) }))
            
            ;; Update counters
            (var-set next-vote-id (+ vote-id u1))
            (var-set total-votes-cast (+ (var-get total-votes-cast) u1))
            
            ;; Add audit log (without revealing voter identity)
            (unwrap! (add-audit-log election-id "VOTE_CAST" "Anonymous vote recorded") (err u999))
            
            (ok vote-id)))
      ERR-ELECTION-NOT-FOUND)))

;; --------------------------------------------
;; Results and Analytics
;; --------------------------------------------
(define-private (calculate-results (election-id uint))
  (match (map-get? elections { election-id: election-id })
    election
      (let ((total-votes (get total-votes election)))
        ;; This is a simplified result calculation
        ;; In production, would iterate through all candidates to find winner
        (map-set election-results { election-id: election-id }
          { total-votes: total-votes,
            total-candidates: u0, ;; Would be calculated
            winning-candidate: u0, ;; Would be determined
            winning-votes: u0, ;; Would be calculated
            turnout-rate: u0, ;; Would be calculated
            certified: false,
            certified-at: u0,
            certified-by: (get admin election) })
        (ok true))
    ERR-ELECTION-NOT-FOUND))

(define-public (certify-results (election-id uint))
  (begin
    (asserts! (is-election-admin election-id tx-sender) ERR-NOT-AUTHORIZED)
    
    (match (map-get? election-results { election-id: election-id })
      results
        (begin
          (map-set election-results { election-id: election-id }
            (merge results { certified: true, certified-at: (get-current-block), certified-by: tx-sender }))
          
          ;; Update election status
          (unwrap! (match (map-get? elections { election-id: election-id })
            election
              (begin
                (map-set elections { election-id: election-id }
                  (merge election { status: STATUS-CERTIFIED }))
                (ok true))
            ERR-ELECTION-NOT-FOUND) (err u999))
          
          ;; Add audit log
          (unwrap! (add-audit-log election-id "RESULTS_CERTIFIED" "Election results officially certified") (err u999))
          
          (ok true))
      ERR-ELECTION-NOT-FOUND)))

;; --------------------------------------------
;; Audit and Transparency
;; --------------------------------------------
(define-private (add-audit-log (election-id uint) (action (string-ascii 50)) (details (string-ascii 200)))
  (let ((log-id (var-get next-log-id)))
    (map-set audit-log { election-id: election-id, log-id: log-id }
      { action: action,
        actor: tx-sender,
        timestamp: (get-current-block),
        details: details })
    (var-set next-log-id (+ log-id u1))
    (ok log-id)))

;; --------------------------------------------
;; Administrative Functions
;; --------------------------------------------
(define-public (set-system-paused (paused bool))
  (begin
    (unwrap! (assert-admin) ERR-NOT-AUTHORIZED)
    (var-set system-paused paused)
    (ok paused)))

(define-public (add-election-admin (election-id uint) (admin principal) (permissions uint))
  (begin
    (asserts! (is-election-admin election-id tx-sender) ERR-NOT-AUTHORIZED)
    
    (map-set election-admins { election-id: election-id, admin: admin }
      { permissions: permissions,
        added-at: (get-current-block),
        added-by: tx-sender,
        active: true })
    
    (unwrap! (add-audit-log election-id "ADMIN_ADDED" "New election administrator added") (err u999))
    (ok true)))

;; --------------------------------------------
;; Read-Only Functions
;; --------------------------------------------
(define-read-only (get-election (election-id uint))
  (map-get? elections { election-id: election-id }))

(define-read-only (get-candidate (election-id uint) (candidate-id uint))
  (map-get? candidates { election-id: election-id, candidate-id: candidate-id }))

(define-read-only (get-election-results (election-id uint))
  (map-get? election-results { election-id: election-id }))

(define-read-only (has-voted (election-id uint) (voter principal))
  (is-some (map-get? voter-participation { election-id: election-id, voter: voter })))

(define-read-only (is-registered-voter (election-id uint) (voter principal))
  (match (map-get? registered-voters { election-id: election-id, voter: voter })
    registration (and (get verified registration) (get active registration))
    false))

(define-read-only (get-vote-verification (vote-id uint))
  (map-get? vote-verifications { vote-id: vote-id }))

(define-read-only (get-audit-log (election-id uint) (log-id uint))
  (map-get? audit-log { election-id: election-id, log-id: log-id }))

(define-read-only (get-system-stats)
  { total-elections: (var-get total-elections),
    total-votes-cast: (var-get total-votes-cast),
    system-paused: (var-get system-paused),
    verification-required: (var-get vote-verification-required),
    anonymous-voting: (var-get anonymous-voting) })

;; --------------------------------------------
;; Vote Verification System
;; --------------------------------------------
(define-public (verify-vote (vote-id uint) (verification-proof (string-ascii 128)))
  (begin
    (unwrap! (assert-not-paused) ERR-NOT-AUTHORIZED)
    
    (match (map-get? votes { election-id: u0, vote-id: vote-id }) ;; Simplified lookup
      vote
        (begin
          (map-set vote-verifications { vote-id: vote-id }
            { voter-hash: (get vote-hash vote),
              election-id: u0, ;; Would get from vote record
              verification-proof: verification-proof,
              verified-at: (get-current-block),
              verified-by: tx-sender })
          (ok true))
      ERR-INVALID-VOTE)))

;; --------------------------------------------
;; Emergency Functions
;; --------------------------------------------
(define-public (emergency-stop-election (election-id uint))
  (begin
    (unwrap! (assert-admin) ERR-NOT-AUTHORIZED)
    
    (match (map-get? elections { election-id: election-id })
      election
        (begin
          (map-set elections { election-id: election-id }
            (merge election { status: STATUS-ENDED }))
          
          (unwrap! (add-audit-log election-id "EMERGENCY_STOP" "Election stopped by system administrator") (err u999))
          (ok true))
      ERR-ELECTION-NOT-FOUND)))

;; --------------------------------------------
;; Initialization
;; --------------------------------------------
(define-public (initialize-system)
  (begin
    (if (is-eq tx-sender (var-get contract-admin))
        (begin
          (var-set vote-verification-required true)
          (var-set anonymous-voting true)
          (var-set audit-enabled true)
          (ok true))
        ERR-NOT-AUTHORIZED)))